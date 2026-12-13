package dev.simpletracker.service;

import dev.simpletracker.logic.v2.GpsPacketCodec;
import dev.simpletracker.logic.v2.V2Events;
import dev.simpletracker.model.v2.V2Protocol;
import dev.simpletracker.logic.v2.V2FrameCodec;
import dev.simpletracker.logic.v2.V2Session;
import dev.simpletracker.logic.v2.V2Session.Rsp;
import dev.simpletracker.logic.v2.V2Session.State;
import dev.simpletracker.model.LoraConfig;
import dev.simpletracker.platform.SerialDeviceInfo;
import dev.simpletracker.platform.SerialTransport;

import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.function.Consumer;

/**
 * High-level, typed blocking API for a SimpleTracker ground station running
 * the V2 binary protocol (spec §4–§6). Owns the {@link V2Session}, exposes
 * one blocking method per spec opcode, and delivers device events through a
 * decoded callback.
 *
 * <p>Methods are blocking with a 5 s response budget: callers are expected to
 * invoke them from the state-machine worker thread, never the UI thread.
 */
public final class GroundStationService {

    /** A device-reported setting row (§4.13). */
    public record SettingRow(String label, int value) {}

    /** Decoded event wrapper delivered to {@link #setEventListener}. */
    public record DeviceEvent(int seq, int eventId, Object event) {}

    private final SerialTransport transport;
    private final V2Session session;
    private final LoggingService log;

    private String groundStationUid;
    private int caps;
    private volatile Runnable onDisconnected;
    private volatile Consumer<DeviceEvent> eventConsumer = e -> {};

    public GroundStationService(SerialTransport transport, LoggingService log) {
        this.transport = transport;
        this.log = log;
        this.session = new V2Session(new V2Session.Transport() {
            @Override public void send(byte[] data) { transport.send(data); }
            @Override public void onDataReceived(Consumer<byte[]> l) {
                transport.onDataReceived(l);
            }
        });
        session.onState(s -> {
            if (s == State.DISCONNECTED) {
                groundStationUid = null;
                Runnable cb = onDisconnected;
                if (cb != null) cb.run();
            }
        });
        session.onEvent((seq, eventId, payload) -> {
            Object decoded = V2Events.parse(eventId, payload);
            log.serial("< EVT " + Integer.toHexString(eventId)
                    + (decoded != null ? " " + decoded : ""));
            eventConsumer.accept(new DeviceEvent(seq, eventId, decoded));
        });
        session.onDebug(line -> log.serial("< DBG " + line));
        session.onMalformed(() -> log.error("Malformed frame dropped (resynced)"));
    }

    /** Decoded device events (on the session executor thread). */
    public void setEventListener(Consumer<DeviceEvent> listener) {
        eventConsumer = listener;
    }

    public void setOnDisconnected(Runnable onDisconnected) {
        this.onDisconnected = onDisconnected;
    }

    public boolean isConnected() {
        return session.isOperational() && transport.isOpen();
    }

    public String groundStationUid() { return groundStationUid; }

    public int caps() { return caps; }

    public boolean capsHas(int bit) { return (caps & bit) != 0; }

    // Connection lifecycle ---------------------------------------------------------

    public List<String> listPorts() { return transport.listPorts(); }

    public SerialDeviceInfo getDeviceInfo(String portName) {
        try { return transport.getDeviceInfo(portName); } catch (Exception e) { return null; }
    }

    public List<SerialDeviceInfo> getSimpleTrackerDevices() {
        try { return transport.getSimpleTrackerDevices(); } catch (Exception e) { return List.of(); }
    }

    /**
     * Open {@code portName}, run the §5.4 connect sequence (HELLO → caps →
     * INFO → SUBS_READ) and report the ground-station UID.
     *
     * @return the UID string on success (OPERATIONAL), null on failure.
     */
    public String connect(String portName) {
        try {
            if (!transport.openPort(portName, 115200)) {
                log.error("Open failed: " + portName);
                return null;
            }
            log.serial("> open " + portName);
            transport.flushInputBuffer();

            caps = session.hello();
            if (!session.isOperational()) {
                log.error("HELLO failed (not a v2 device?)");
                transport.closePort();
                return null;
            }
            log.serial("> HELLO caps=" + String.format("0x%04X", caps));
            // HELLO payload: [fw_major][fw_minor][caps u16][uid u32] — the
            // ground-station UID comes from HELLO (INFO carries no UID).
            groundStationUid = session.lastHelloUid();
            if (groundStationUid == null) {
                log.error("HELLO carried no UID");
                return null;
            }

            Rsp info = send(V2Protocol.OP_INFO);
            if (info == null) {
                // do not leak an open port / OPERATIONAL session: the
                // provider would show DISCONNECTED while the port stays open
                log.error("INFO after HELLO failed");
                session.markDisconnected();
                transport.closePort();
                return null;
            }
            Rsp subs = send(V2Protocol.OP_SUBS_READ);
            log.serial("> SUBS_READ rows=" + (subs != null && subs.payload().length > 0
                    ? subs.payload()[0] & 0xFF : "?"));
            if (subs == null) {
                log.error("SUBS_READ after HELLO failed");
                session.markDisconnected();
                transport.closePort();
                return null;
            }
            return groundStationUid;
        } catch (Exception e) {
            // any unexpected throw mid-sequence must not leak an open port
            // in OPERATIONAL state (the provider would show DISCONNECTED)
            log.error("Connect failed: " + e);
            session.markDisconnected();
            try {
                transport.closePort();
            } catch (RuntimeException ignored) {
            }
            return null;
        }
    }

    public void disconnect() {
        groundStationUid = null;
        session.markDisconnected();
        try { transport.closePort(); } catch (Exception ignored) {}
        log.info("Disconnected");
    }

    public void dispose() {
        session.dispose();
        try { transport.dispose(); } catch (Exception ignored) {}
    }

    // Operation surface (§4) ---------------------------------------------------------

    /** Send the HELLO-gated op and surface NOT_SUPPORTED as a log line. */
    private Rsp send(int opcode) {
        return send(opcode, new byte[0]);
    }

    private Rsp send(int opcode, byte[] payload) {
        if (!session.isOperational()) {
            log.error("Op " + Integer.toHexString(opcode) + " while not OPERATIONAL");
            return null;
        }
        Rsp rsp = session.send(opcode, payload);
        if (rsp != null && !rsp.ok()) {
            log.error("Op " + Integer.toHexString(opcode) + " -> RSP_ERR "
                    + rsp.errorCode());
        }
        return rsp;
    }

    /** INFO (§4.2): [freq u32][sf][bw][cr][txpwr][mode][vbat u16][uptime u32][fw 0]. */
    public long[] info() {
        Rsp rsp = send(V2Protocol.OP_INFO);
        if (rsp == null || !rsp.ok() || rsp.payload().length < 16) return null;
        byte[] p = rsp.payload();
        long freq = (p[0] & 0xFFL) | ((p[1] & 0xFFL) << 8) | ((p[2] & 0xFFL) << 16)
                | ((p[3] & 0xFFL) << 24);
        return new long[]{ freq, p[4] & 0xFF, p[5] & 0xFF, p[6] & 0xFF,
                (byte) p[7], p[8] & 0xFF,
                (p[9] & 0xFF) | ((p[10] & 0xFF) << 8),
                (p[11] & 0xFFL) | ((p[12] & 0xFFL) << 8) | ((p[13] & 0xFFL) << 16)
                        | ((p[14] & 0xFFL) << 24) };
    }

    /** RADIO_CONFIG (§4.3): apply freq/sf/bw/cr/txPower and re-enter RX. */
    public boolean radioConfig(LoraConfig config, int txPower) {
        // pure args — send() prepends the opcode byte (spec §4)
        byte[] payload = new byte[8];
        long f = config.frequencyHz();
        payload[0] = (byte) f; payload[1] = (byte) (f >> 8);
        payload[2] = (byte) (f >> 16); payload[3] = (byte) (f >> 24);
        payload[4] = (byte) config.spreadingFactor();
        payload[5] = (byte) config.bandwidth();
        payload[6] = (byte) config.codingRate();
        payload[7] = (byte) txPower;
        Rsp rsp = send(V2Protocol.OP_RADIO_CONFIG, payload);
        return rsp != null && rsp.ok();
    }

    /** RADIO_READ (§4.4): 8 B radio prefix [freq u32][sf][bw][cr][txpwr]. */
    public long[] radioRead() {
        Rsp rsp = send(V2Protocol.OP_RADIO_READ);
        if (rsp == null || !rsp.ok() || rsp.payload().length < 8) return null;
        byte[] p = rsp.payload();
        long freq = (p[0] & 0xFFL) | ((p[1] & 0xFFL) << 8) | ((p[2] & 0xFFL) << 16)
                | ((p[3] & 0xFFL) << 24);
        return new long[]{ freq, p[4] & 0xFF, p[5] & 0xFF, p[6] & 0xFF, (byte) p[7] };
    }

    /** DISCOVER (§4.5): stream EVT_DISCOVERED/DISCOVERY_DONE until the window. */
    public boolean discover(int windowMs, int maxDevices) {
        byte[] payload = new byte[]{ (byte) (windowMs & 0xFF),
                (byte) ((windowMs >> 8) & 0xFF), (byte) maxDevices };
        Rsp rsp = send(V2Protocol.OP_DISCOVER, payload);
        return rsp != null && rsp.ok();
    }

    /** DISCOVER with the default window (6000 ms). */
    public boolean discover() { return discover(6000, 10); }

    /** DISCOVER_CANCEL (§4.6). */
    public boolean discoverCancel() {
        Rsp rsp = send(V2Protocol.OP_DISCOVER_CANCEL);
        return rsp != null && rsp.ok();
    }

    /** PAIR (§4.7): direct manual pairing on a dedicated channel. */
    public boolean pairDirect(String uid, LoraConfig config) {
        byte[] payload = new byte[10];
        System.arraycopy(uidBytes(uid), 0, payload, 0, 4);
        long f = config.frequencyHz();
        payload[4] = (byte) f; payload[5] = (byte) (f >> 8);
        payload[6] = (byte) (f >> 16); payload[7] = (byte) (f >> 24);
        payload[8] = (byte) config.spreadingFactor();
        payload[9] = (byte) config.bandwidth();
        Rsp rsp = send(V2Protocol.OP_PAIR, payload);
        return rsp != null && rsp.ok();
    }

    /** SUBSCRIBE (§4.8): flags bit 0 = AUTO_PAIR, bit 1 = LOCAL_FIX_STREAM. */
    public boolean subscribe(String uid, int flags) {
        byte[] payload = new byte[5];
        System.arraycopy(uidBytes(uid), 0, payload, 0, 4);
        payload[4] = (byte) flags;
        Rsp rsp = send(V2Protocol.OP_SUBSCRIBE, payload);
        return rsp != null && rsp.ok();
    }

    /** UNSUBSCRIBE (§4.9). */
    public boolean unsubscribe(String uid) {
        byte[] payload = new byte[4];
        System.arraycopy(uidBytes(uid), 0, payload, 0, 4);
        Rsp rsp = send(V2Protocol.OP_UNSUBSCRIBE, payload);
        return rsp != null && rsp.ok();
    }

    /** SUBS_READ (§4.10): [n][uid u32][flags u8]×n. */
    public Map<String, Integer> subsRead() {
        Map<String, Integer> out = new LinkedHashMap<>();
        Rsp rsp = send(V2Protocol.OP_SUBS_READ);
        if (rsp == null || !rsp.ok() || rsp.payload().length < 1) return out;
        byte[] p = rsp.payload();
        int n = p[0] & 0xFF;
        for (int i = 0; i < n; i++) {
            int off = 1 + i * 5;
            if (off + 5 > p.length) break;
            String uid = String.format("%08x",
                    (p[off] & 0xFFL) | ((p[off + 1] & 0xFFL) << 8)
                    | ((p[off + 2] & 0xFFL) << 16) | ((p[off + 3] & 0xFFL) << 24));
            out.put(uid, p[off + 4] & 0xFF);
        }
        return out;
    }

    /** VOLTAGE_REQ (§4.12): an air round trip — allow > 5 s via EVT_VOLTAGE. */
    public boolean voltageReq(String uid) {
        byte[] payload = new byte[4];
        System.arraycopy(uidBytes(uid), 0, payload, 0, 4);
        Rsp rsp = send(V2Protocol.OP_VOLTAGE_REQ, payload);
        return rsp != null && rsp.ok();
    }

    /**
     * SETTINGS_GET (§4.13). Returns {@code null} when the command failed
     * (timeout / error) and an empty map for a valid but empty table.
     */
    public Map<String, Integer> settingsGet() {
        Map<String, Integer> out = new LinkedHashMap<>();
        Rsp rsp = send(V2Protocol.OP_SETTINGS_GET);
        if (rsp == null || !rsp.ok()) return null;
        byte[] p = rsp.payload();
        int n = p.length > 0 ? (p[0] & 0xFF) : 0;
        for (int i = 0; i < n; i++) {
            int off = 1 + i * 5;
            if (off + 5 > p.length) break;
            out.put(String.valueOf((char) (p[off] & 0xFF)),
                    (p[off + 1] & 0xFF) | ((p[off + 2] & 0xFF) << 8)
                    | ((p[off + 3] & 0xFF) << 16) | ((p[off + 4] & 0xFF) << 24));
        }
        return out;
    }

    /** SETTINGS_SET (§4.14): applies radio-able labels immediately. */
    public boolean settingsSet(String label, int value) {
        byte[] payload = new byte[5];
        payload[0] = (byte) (label.charAt(0) & 0xFF);
        payload[1] = (byte) value; payload[2] = (byte) (value >> 8);
        payload[3] = (byte) (value >> 16); payload[4] = (byte) (value >> 24);
        Rsp rsp = send(V2Protocol.OP_SETTINGS_SET, payload);
        return rsp != null && rsp.ok();
    }

    /** REBOOT (§4.16): RSP_OK then reset (~100 ms; port re-enumerates). */
    public boolean reboot() {
        Rsp rsp = send(V2Protocol.OP_REBOOT);
        if (rsp != null && rsp.ok()) {
            // the port re-enumerates; treat as disconnect until auto-detect
            groundStationUid = null;
            session.markDisconnected();
            return true;
        }
        return false;
    }

    /** DEBUG_MODE (§4.17). */
    public boolean debugMode(boolean on) {
        Rsp rsp = send(V2Protocol.OP_DEBUG_MODE, new byte[]{ (byte) (on ? 1 : 0) });
        return rsp != null && rsp.ok();
    }

    private static byte[] uidBytes(String uidHex) {
        String s = uidHex.replaceAll("[^0-9a-fA-F]", "");
        byte[] out = new byte[4];
        for (int i = 0; i < 4; i++) {
            out[i] = (byte) Integer.parseInt(s.substring((3 - i) * 2, (3 - i) * 2 + 2), 16);
        }
        return out;
    }

    // Wiring ----------------------------------------------------------------------------

    /** Wire transport callbacks. Must be called once after construction. */
    public void wireTransportEvents() {
        transport.onError(t -> log.error("Transport error: " + t));
        transport.onDone(() -> session.markDisconnected());
    }
}
