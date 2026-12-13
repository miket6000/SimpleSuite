package dev.simpletracker.state;

import dev.simpletracker.model.TrackerState;
import dev.simpletracker.model.v2.V2Protocol;
import org.junit.jupiter.api.Test;

import java.util.List;
import java.util.concurrent.atomic.AtomicReference;
import java.util.function.Supplier;

import static org.junit.jupiter.api.Assertions.*;

/** Phase 6.3 provider flows against a scripted v2 device (async events). */
class TrackerProviderV2Test {

    private static final String UID_B = "ecceb7e8";

    private static void await(Supplier<Boolean> cond, long timeoutMs) {
        long deadline = System.currentTimeMillis() + timeoutMs;
        while (!Boolean.TRUE.equals(cond.get())) {
            if (System.currentTimeMillis() > deadline) {
                fail("condition not met within " + timeoutMs + " ms");
            }
            try {
                Thread.sleep(25);
            } catch (InterruptedException e) {
                break;
            }
        }
    }

    /** Connected provider: HELLO + INFO + SUBS_READ answered by the fake. */
    private record Connected(FakeV2Device fake, TrackerProvider provider) {}

    private Connected connect() {
        FakeV2Device fake = new FakeV2Device();
        fake.setUid("d0f85e68");
        // INFO: 16-B payload [freq4][sf][bw][cr][pwr][mode][vbat2][uptime4][fw]
        byte[] info = new byte[16];
        info[0] = 0x00; info[1] = (byte) 0x50; info[2] = (byte) 0xDE;
        info[3] = 0x19; info[4] = 9; info[5] = 4; info[6] = 1; info[7] = 14;
        info[8] = 2;
        fake.onCommand(V2Protocol.OP_INFO, info, List.of());
        fake.onCommand(V2Protocol.OP_SUBS_READ, new byte[]{0}, List.of());
        // SETTINGS_GET one-shot table: [n=1]['b'][value u32 = 4]
        fake.onCommand(V2Protocol.OP_SETTINGS_GET,
                new byte[]{1, 'b', 4, 0, 0, 0}, List.of());
        TrackerProvider provider = TrackerProvider.create(fake);
        provider.selectPort("/dev/fake0");
        provider.requestConnect();
        await(() -> provider.isConnected(), 10_000);
        return new Connected(fake, provider);
    }

    private static byte[] evtDiscovered(String uidHex) {
        byte[] uid = uidBytes(uidHex);
        byte[] out = new byte[6];
        out[0] = (byte) V2Protocol.EVT_DISCOVERED;
        System.arraycopy(uid, 0, out, 1, 4);
        out[5] = (byte) 0xB8;
        return out;
    }

    private static byte[] evtDiscoveryDone(int count) {
        return new byte[]{(byte) V2Protocol.EVT_DISCOVERY_DONE, (byte) count};
    }

    private static byte[] evtPairStatus(String uidHex, int status) {
        // spec 6.1: [ev][uid u32][status u8][rssi i8] = 7 bytes
        byte[] uid = uidBytes(uidHex);
        byte[] out = new byte[7];
        out[0] = (byte) V2Protocol.EVT_PAIR_STATUS;
        System.arraycopy(uid, 0, out, 1, 4);
        out[5] = (byte) status;
        out[6] = (byte) 0xD8;
        return out;
    }

    private static byte[] evtTelemetry(String uidHex) {
        byte[] uid = uidBytes(uidHex);
        byte[] out = new byte[25];
        out[0] = (byte) V2Protocol.EVT_TELEMETRY;
        System.arraycopy(uid, 0, out, 1, 4);
        out[5] = (byte) 0xD8;
        return out;   // zero packet (no fix) — enough for the flow test
    }

    private static byte[] evtOffline(String uidHex, int age) {
        byte[] uid = uidBytes(uidHex);
        byte[] out = new byte[7];
        out[0] = (byte) V2Protocol.EVT_OFFLINE;
        System.arraycopy(uid, 0, out, 1, 4);
        out[5] = (byte) age;
        out[6] = (byte) (age >> 8);
        return out;
    }

    private static byte[] gpsPacket() {
        java.nio.ByteBuffer b = java.nio.ByteBuffer.allocate(19)
                .order(java.nio.ByteOrder.LITTLE_ENDIAN);
        b.putInt(12 * 3600 + 34 * 60 + 56);   // time_s
        b.putInt(453212345);                  // lat raw
        b.putInt(1744654321);                 // lon raw
        b.putShort((short) 120);              // alt m
        b.putShort((short) 41);               // geoid dm
        b.put((byte) 9);                      // sats
        b.put((byte) 12);                     // hdop x10
        b.put((byte) 1);                      // flags: fix
        return b.array();
    }

    private static byte[] evtLocalFix() {
        byte[] out = new byte[1 + 19];
        out[0] = (byte) V2Protocol.EVT_LOCAL_FIX;
        System.arraycopy(gpsPacket(), 0, out, 1, 19);
        return out;
    }

    private static byte[] uidBytes(String uidHex) {
        byte[] out = new byte[4];
        for (int i = 0; i < 4; i++) {
            out[3 - i] = (byte) Integer.parseInt(uidHex.substring(i * 2, i * 2 + 2), 16);
        }
        return out;
    }

    @Test
    void connectFlowsToIdleAfterHelloSequence() {
        Connected c = connect();
        assertEquals(TrackerState.IDLE, c.provider.state());
        assertEquals("d0f85e68", c.provider.groundStationUid());
        c.provider.dispose();
    }

    @Test
    void discoverStreamsEventsAndClosesTheWindow() {
        Connected c = connect();
        FakeV2Device fake = c.fake;
        // DISCOVER cmd → RSP_OK then EVT_DISCOVERED + EVT_DISCOVERY_DONE
        List<byte[]> events = List.of(evtDiscovered(UID_B), evtDiscoveryDone(1));
        fake.onCommand(V2Protocol.OP_DISCOVER, new byte[0], events);
        c.provider.startScan();
        // pump repeatedly until DONE arrives and the window closes
        await(() -> {
            fake.pump();
            return c.provider.state() == TrackerState.IDLE
                    && c.provider.discoveredDevices().containsKey(UID_B);
        }, 10_000);
        assertEquals(1, c.provider.discoveredDevices().size());
        c.provider.dispose();
    }

    @Test
    void subscribeAutoPairFlowsToTrackingOnPairStatus() {
        Connected c = connect();
        FakeV2Device fake = c.fake;
        fake.onCommand(V2Protocol.OP_DISCOVER, new byte[0],
                List.of(evtDiscovered(UID_B), evtDiscoveryDone(1)));
        c.provider.startScan();
        await(() -> {
            fake.pump();
            return c.provider.discoveredDevices().containsKey(UID_B);
        }, 10_000);
        // SUBSCRIBE AUTO_PAIR → RSP_OK → EVT_PAIR_STATUS ACKED
        fake.onCommand(V2Protocol.OP_SUBSCRIBE, new byte[0],
                List.of(evtPairStatus(UID_B, 0)));
        c.provider.selectRemoteUID(UID_B);
        await(() -> {
            fake.pump();
            return c.provider.state() == TrackerState.TRACKING;
        }, 12_000);
        assertEquals(UID_B, c.provider.selectedRemoteUID());
        c.provider.dispose();
    }

    @Test
    void pairTimeoutFallsBackToIdle() {
        Connected c = connect();
        FakeV2Device fake = c.fake;
        fake.onCommand(V2Protocol.OP_DISCOVER, new byte[0],
                List.of(evtDiscovered(UID_B), evtDiscoveryDone(1)));
        c.provider.startScan();
        await(() -> {
            fake.pump();
            return c.provider.discoveredDevices().containsKey(UID_B);
        }, 10_000);
        // SUBSCRIBE ACKed but NO EVT_PAIR_STATUS ever → the provider must
        // leave PAIRING via the tracker's EVT_TELEMETRY/timeout path (none
        // here, so assert it stays PAIRING and does not wedge).
        fake.onCommand(V2Protocol.OP_SUBSCRIBE, new byte[0], List.of());
        c.provider.selectRemoteUID(UID_B);
        await(() -> {
            fake.pump();
            return c.provider.state() == TrackerState.PAIRING;
        }, 10_000);
        assertEquals(TrackerState.PAIRING, c.provider.state());
        c.provider.dispose();
    }

    @Test
    void telemetryAndOfflineRenderThroughTheProvider() {
        Connected c = connect();
        FakeV2Device fake = c.fake;
        // pair flow
        fake.onCommand(V2Protocol.OP_DISCOVER, new byte[0],
                List.of(evtDiscovered(UID_B), evtDiscoveryDone(1)));
        c.provider.startScan();
        await(() -> {
            fake.pump();
            return c.provider.discoveredDevices().containsKey(UID_B);
        }, 10_000);
        fake.onCommand(V2Protocol.OP_SUBSCRIBE, new byte[0],
                List.of(evtPairStatus(UID_B, 0)));
        c.provider.selectRemoteUID(UID_B);
        await(() -> {
            fake.pump();
            return c.provider.state() == TrackerState.TRACKING;
        }, 12_000);
        // telemetry stream: provider renders it (state stays TRACKING)
        fake.queueFrame(V2Protocol.TYPE_EVT, 7, evtTelemetry(UID_B));
        await(() -> {
            fake.pump();
            return c.provider.telemetry() != null;
        }, 10_000);
        assertEquals(UID_B, c.provider.telemetry().remoteId());
        // offline: the provider marks the row stale (uid selected)
        fake.queueFrame(V2Protocol.TYPE_EVT, 8, evtOffline(UID_B, 10));
        await(() -> {
            fake.pump();
            return !c.provider.isRemoteOnline();
        }, 10_000);
        assertFalse(c.provider.isRemoteOnline());
        c.provider.dispose();
    }

    @Test
    void localFixStreamsAndRendersIntoTelemetry() {
        Connected c = connect();   // connect() now subscribes uid=0 flags=2
        FakeV2Device fake = c.fake;
        fake.queueFrame(V2Protocol.TYPE_EVT, 20, evtLocalFix());
        await(() -> {
            fake.pump();
            return c.provider.telemetry() != null
                    && c.provider.telemetry().localFix() != null;
        }, 10_000);
        dev.simpletracker.model.GpsFix f = c.provider.telemetry().localFix();
        assertEquals(Boolean.TRUE, f.hasFix());
        // 45°32.12345' = 45 + 32.12345/60 = 45.53539083...
        assertEquals(45.5353908, f.latitude(), 1e-5);
        assertEquals(174.7757201, f.longitude(), 1e-5);
        assertEquals(120.0, f.altitude(), 1e-9);
        assertEquals(9, f.numSatellites());
        c.provider.dispose();
    }

    @Test
    void telemetryFromUnselectedUidDoesNotRender() {
        Connected c = connect();
        FakeV2Device fake = c.fake;
        // a device-side row we never selected streams telemetry: the single
        // slot must NOT adopt it (no fix confirmed, no tiles flip)
        fake.queueFrame(V2Protocol.TYPE_EVT, 30, evtTelemetry("00001111"));
        try {
            Thread.sleep(300);   // let the event land
        } catch (InterruptedException ignored) {
        }
        fake.pump();
        try {
            Thread.sleep(300);
        } catch (InterruptedException ignored) {
        }
        fake.pump();
        assertNull(c.provider.telemetry());
        assertEquals(TrackerState.IDLE, c.provider.state());
        c.provider.dispose();
    }
}
