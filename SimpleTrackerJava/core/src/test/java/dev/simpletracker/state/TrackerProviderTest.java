package dev.simpletracker.state;

import dev.simpletracker.model.DiscoveredDevice;
import dev.simpletracker.model.TelemetryModel;
import dev.simpletracker.model.TrackerState;
import dev.simpletracker.service.SettingsService;

import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

import java.nio.file.Files;
import java.nio.file.Path;
import java.util.Arrays;
import java.util.List;
import java.util.Map;
import java.util.function.Supplier;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

class TrackerProviderTest {

    private FakeSerialTransport transport;
    private TrackerProvider provider;
    private Path logDir;

    @BeforeEach
    void setUp() throws Exception {
        transport = new FakeSerialTransport();
        transport.defaultResponses();
        provider = TrackerProvider.create(transport);
        logDir = Files.createTempDirectory("tracker-provider-test");
        provider.start(logDir);
    }

    @AfterEach
    void tearDown() {
        provider.dispose();
    }

    private void await(Supplier<Boolean> condition) {
        long deadline = System.currentTimeMillis() + 8000;
        while (System.currentTimeMillis() < deadline) {
            if (condition.get()) {
                return;
            }
            sleep(25);
        }
        throw new AssertionError("Timed out waiting for condition");
    }

    private static void sleep(long ms) {
        try {
            Thread.sleep(ms);
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            throw new AssertionError(e);
        }
    }

    @Test
    void connectsToPortAndReachesIdle() {

        provider.selectPort("/dev/ttyACM0");
        provider.selectPort("/dev/ttyACM0");
        provider.requestConnect();

        await(() -> provider.state() == TrackerState.IDLE);
        assertEquals("A1B2C3D4", provider.groundStationUid());
        assertEquals("/dev/ttyACM0", provider.selectedPort());

        // UID was exchanged, and available ports are surfaced to the UI.
        assertTrue(transport.sent.stream().anyMatch(s -> s.startsWith("UID")));
        assertNotNull(provider.availablePorts());
    }

    @Test
    void discoveryScanMergesFoundDevice() throws Exception {
        provider.selectPort("/dev/ttyACM0");
        provider.requestConnect();
        await(() -> provider.state() == TrackerState.IDLE);

        transport.sequence("D",
                "1 A1B2C3D4,-45",         // first poll: one device found
                "NONE",                    // subsequent polls: nothing new
                "NONE");
        // Neutralise the sweep so it doesn't instantly upgrade the discovery
        // device (the default R reply would be heard on CH1 immediately).
        transport.sequence("R", "NONE");

        provider.startScan();
        await(() -> provider.isScanning());

        await(() -> {
            Map<String, DiscoveredDevice> devices = provider.discoveredDevices();
            return devices.containsKey("A1B2C3D4")
                    && devices.get("A1B2C3D4").rssi() == -45;
        });

        provider.stopScan();
        await(() -> provider.state() == TrackerState.IDLE);
    }

    @Test
    void selectRemoteUIDPairsAndTracks() {
        provider.selectPort("/dev/ttyACM0");
        provider.requestConnect();
        await(() -> provider.state() == TrackerState.IDLE);

        transport.sequence("D", "1 A1B2C3D4,-45", "NONE", "NONE");
        // Neutralise the sweep AND leave CH1 silent for the connect-time
        // audit. The sweep reads R once on CH1 before the scan is stopped,
        // the audit dwells CH1 four times, then the tracking loop backfills
        // a telemetry packet from the default R reply.
        transport.sequence("R", "NONE", "NONE", "NONE", "NONE", "NONE", "NONE");
        provider.startScan();
        await(() -> provider.discoveredDevices().containsKey("A1B2C3D4"));
        provider.stopScan();
        await(() -> provider.state() == TrackerState.IDLE);

        provider.selectRemoteUID("A1B2C3D4");

        await(() -> provider.state() == TrackerState.TRACKING);
        assertEquals("A1B2C3D4", provider.selectedRemoteUID());
        assertTrue(provider.isPaired());

        await(() -> provider.telemetry() != null);
        TelemetryModel telemetry = provider.telemetry();
        assertNotNull(telemetry.remoteFix());
        assertTrue(transport.sent.stream().anyMatch(s -> s.startsWith("PAIR")));

        // The tracking channel was audited and assigned lazily at connect.
        DiscoveredDevice device = provider.discoveredDevices().get("A1B2C3D4");
        assertTrue(device.hasChannel());
        assertEquals(SettingsService.CHANNEL_PRESETS.get(1).name(), device.channelName());

        // Starting a scan while TRACKING is a no-op (blocked to keep the radio
        // locked onto the tracked tracker).
        provider.startScan();
        sleep(300);
        assertEquals(TrackerState.TRACKING, provider.state());

        provider.requestDisconnect();
        await(() -> provider.state() == TrackerState.DISCONNECTED);
        assertFalse(provider.isConnected());
    }

    @Test
    void combinedScanFindsDiscoveryAndChannelTrackersInOneLoop() {
        provider.selectPort("/dev/ttyACM0");
        provider.requestConnect();
        await(() -> provider.state() == TrackerState.IDLE);

        // Discovery hears A1B2C3D4 (unpaired); the sweep hears B2C3D4E5 on CH1.
        // Once the sweep reaches CH2 it re-hears A1B2C3D4 via the default R
        // reply, exercising the unpaired -> paired upgrade path.
        transport.sequence("D", "1 A1B2C3D4,-45", "NONE");
        transport.sequence("R", "B2C3D4E5 -60", "NONE");

        provider.startScan();
        await(() -> provider.isScanning());

        // Discovery phase merges an unpaired tracker.
        await(() -> {
            DiscoveredDevice d = provider.discoveredDevices().get("A1B2C3D4");
            return d != null && !d.isPaired() && d.rssi() == -45;
        });

        // One cycle advances straight into the channel sweep.
        await(() -> provider.isChannelSweeping() && provider.channelScanCurrent() >= 1);

        // Sweep auto-merges a paired tracker (no separate adopt step).
        await(() -> {
            DiscoveredDevice d = provider.discoveredDevices().get("B2C3D4E5");
            return d != null && d.isPaired() && d.rssi() == -60;
        });

        // A discovery-found tracker heard again on the sweep upgrades to paired.
        await(() -> {
            DiscoveredDevice d = provider.discoveredDevices().get("A1B2C3D4");
            return d != null && d.isPaired();
        });

        provider.stopScan();
        await(() -> provider.state() == TrackerState.IDLE);
        assertFalse(provider.isChannelSweeping());
        // Trackers persist in the shared list after the scan stops.
        assertTrue(provider.discoveredDevices().containsKey("A1B2C3D4"));
        assertTrue(provider.discoveredDevices().containsKey("B2C3D4E5"));
    }

    private static String[] nones(int n) {
        String[] arr = new String[n];
        Arrays.fill(arr, "NONE");
        return arr;
    }

    @Test
    void connectAvoidsChannelAlreadyInUse() {
        provider.selectPort("/dev/ttyACM0");
        provider.requestConnect();
        await(() -> provider.state() == TrackerState.IDLE);

        // A1B2C3D4 is discovered, then heard on CH1 during the sweep: it is
        // auto-paired on CH1 (occupied). C4D5E6F7 is only ever discovery-found.
        transport.sequence("D", "2 A1B2C3D4,-45 C4D5E6F7,-50", "NONE");
        String[] replies = new String[101];
        replies[0] = "A1B2C3D4 -60";
        Arrays.fill(replies, 1, replies.length, "NONE");
        transport.sequence("R", replies);

        provider.startScan();
        await(() -> provider.isScanning());
        // Let the sweep reach the end of CH1 so it is recorded as occupied.
        await(() -> provider.channelScanCurrent() >= 2);
        provider.stopScan();
        await(() -> provider.state() == TrackerState.IDLE);

        DiscoveredDevice onChannelOne = provider.discoveredDevices().get("A1B2C3D4");
        assertTrue(onChannelOne.isPaired());
        assertEquals(SettingsService.CHANNEL_PRESETS.get(1).name(), onChannelOne.channelName());

        // Connecting a discovery-only device must not steal the busy CH1.
        provider.selectRemoteUID("C4D5E6F7");
        await(() -> {
            DiscoveredDevice d = provider.discoveredDevices().get("C4D5E6F7");
            return d != null && d.hasChannel();
        });
        assertEquals(SettingsService.CHANNEL_PRESETS.get(2).name(),
                provider.discoveredDevices().get("C4D5E6F7").channelName());
        assertTrue(transport.sent.stream().anyMatch(s -> s.startsWith("PAIR C4D5E6F7")));
    }

    @Test
    void connectSkipsExplicitlyOccupiedChannel() {
        provider.selectPort("/dev/ttyACM0");
        provider.requestConnect();
        await(() -> provider.state() == TrackerState.IDLE);

        transport.sequence("D", "1 A1B2C3D4,-45", "NONE");
        transport.sequence("R", nones(100));
        provider.startScan();
        await(() -> provider.discoveredDevices().containsKey("A1B2C3D4"));
        provider.stopScan();
        await(() -> provider.state() == TrackerState.IDLE);

        provider.markChannelOccupiedForTest(1);

        provider.selectRemoteUID("A1B2C3D4");
        await(() -> provider.discoveredDevices().get("A1B2C3D4").hasChannel());
        assertEquals(SettingsService.CHANNEL_PRESETS.get(2).name(),
                provider.discoveredDevices().get("A1B2C3D4").channelName());
    }

    @Test
    void noFreeChannelLeavesDeviceUnpaired() {
        provider.selectPort("/dev/ttyACM0");
        provider.requestConnect();
        await(() -> provider.state() == TrackerState.IDLE);

        transport.sequence("D", "1 A1B2C3D4,-45", "NONE");
        transport.sequence("R", nones(100));
        provider.startScan();
        await(() -> provider.discoveredDevices().containsKey("A1B2C3D4"));
        provider.stopScan();
        await(() -> provider.state() == TrackerState.IDLE);

        for (int i = 1; i <= 24; i++) {
            provider.markChannelOccupiedForTest(i);
        }

        provider.selectRemoteUID("A1B2C3D4");
        await(() -> provider.allocationError() != null);

        assertEquals(TrackerState.IDLE, provider.state());
        DiscoveredDevice device = provider.discoveredDevices().get("A1B2C3D4");
        assertFalse(device.isPaired());
        assertFalse(device.hasChannel());
        assertFalse(transport.sent.stream().anyMatch(s -> s.startsWith("PAIR")));
    }

    @Test
    void pairFailureReleasesReservationAndRetries() {
        provider.selectPort("/dev/ttyACM0");
        provider.requestConnect();
        await(() -> provider.state() == TrackerState.IDLE);

        transport.sequence("D", "1 A1B2C3D4,-45", "NONE");
        transport.sequence("R", nones(100));
        provider.startScan();
        await(() -> provider.discoveredDevices().containsKey("A1B2C3D4"));
        provider.stopScan();
        await(() -> provider.state() == TrackerState.IDLE);

        transport.responses.put("PAIR", "ERR");
        provider.selectRemoteUID("A1B2C3D4");
        await(() -> provider.allocationError() != null);
        await(() -> provider.state() == TrackerState.IDLE);

        DiscoveredDevice failed = provider.discoveredDevices().get("A1B2C3D4");
        assertFalse(failed.isPaired());
        assertFalse(failed.hasChannel());
        assertTrue(transport.sent.stream().anyMatch(s -> s.startsWith("PAIR A1B2C3D4")));

        // Retry re-audits from scratch; the released CH1 is free again.
        // A short fresh sequence: audit dwells CH1 four times, then the
        // default GGA backfills immediately for the PAIR ACK + telemetry.
        transport.sequence("R", "NONE", "NONE", "NONE", "NONE", "NONE");
        transport.responses.put("PAIR", "OK");
        provider.selectRemoteUID("A1B2C3D4");
        await(() -> provider.state() == TrackerState.TRACKING);
        assertEquals(SettingsService.CHANNEL_PRESETS.get(1).name(),
                provider.discoveredDevices().get("A1B2C3D4").channelName());
    }

    @Test
    void sweepUpgradedDeviceSwitchesWithoutPair() {
        provider.selectPort("/dev/ttyACM0");
        provider.requestConnect();
        await(() -> provider.state() == TrackerState.IDLE);

        // The default R reply carries a GGA from A1B2C3D4, so the sweep hears
        // it on CH1 and auto-pairs it there (no PAIR needed).
        transport.sequence("D", "1 A1B2C3D4,-45", "NONE");
        provider.startScan();
        await(() -> provider.isScanning());
        await(() -> {
            DiscoveredDevice d = provider.discoveredDevices().get("A1B2C3D4");
            return d != null && d.isPaired();
        });
        provider.stopScan();
        await(() -> provider.state() == TrackerState.IDLE);

        provider.selectRemoteUID("A1B2C3D4");
        await(() -> provider.state() == TrackerState.TRACKING);
        assertEquals(SettingsService.CHANNEL_PRESETS.get(1).name(),
                provider.discoveredDevices().get("A1B2C3D4").channelName());
        assertFalse(transport.sent.stream().anyMatch(s -> s.startsWith("PAIR")));
    }

    @Test
    void sendRawCommandRoundTrips() throws Exception {
        provider.selectPort("/dev/ttyACM0");
        provider.requestConnect();
        await(() -> provider.state() == TrackerState.IDLE);

        String reply = provider.sendRawCommand("UID");
        assertEquals("A1B2C3D4", reply);

        transport.sequence("GET f", "434000000");
        String freq = provider.sendRawCommand("GET f");
        assertEquals("434000000", freq);
    }
}