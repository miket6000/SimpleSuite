package dev.simpletracker.state;

import dev.simpletracker.model.TrackerState;
import org.junit.jupiter.api.Assumptions;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

import java.nio.file.Files;
import java.nio.file.Path;
import java.util.function.Supplier;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

/**
 * End-to-end validation against a real ground-station capture from the
 * Flutter app: auto-connect, discovery scan, pairing and tracking must all
 * reproduce the same state machine with the same serial traffic.
 */
class TrackerReplayTest {

    private static final Path LOG = findCapture();

    private static Path findCapture() {
        Path base = Path.of(System.getProperty("user.dir"));
        return java.util.List.of(
                        base.resolve("../SimpleTracker/tracker_2026-03-16_20-49-30.log"),
                        base.resolve("../..").resolve("SimpleTracker/tracker_2026-03-16_20-49-30.log"),
                        base.resolve("SimpleTracker/tracker_2026-03-16_20-49-30.log"))
                .stream()
                .filter(Files::isRegularFile)
                .findFirst()
                .orElse(base.resolve("../SimpleTracker/tracker_2026-03-16_20-49-30.log"));
    }

    private ReplayTransport transport;
    private TrackerProvider provider;
    private Path logDir;

    @BeforeEach
    void setUp() throws Exception {
        Assumptions.assumeTrue(Files.isRegularFile(LOG),
                "replay capture missing: " + LOG);
        transport = ReplayTransport.fromLog(LOG);
        provider = TrackerProvider.create(transport);
        logDir = Files.createTempDirectory("tracker-replay-test");
        provider.start(logDir);
    }

    @Test
    void replaysConnectScanPairTrack()
            throws Exception {
        // Auto-connect mirrors the logged session ("connecting → idle").
        await(() -> provider.state() == TrackerState.IDLE, 30_000);
        assertEquals("c1b425cd", provider.groundStationUid());

        // Discovery scan: the capture eventually finds 6f036372 / 85a3f70c.
        provider.startScan();
        await(() -> provider.discoveredDevices().containsKey("6f036372"), 90_000);
        provider.stopScan();
        await(() -> provider.state() == TrackerState.IDLE, 10_000);

        // Replay the same PAIR + first-GGA the operator did by selecting the device.
        provider.selectRemoteUID("6f036372");
        await(() -> provider.state() == TrackerState.TRACKING, 30_000);
        await(() -> provider.telemetry() != null, 10_000);

        // The capture's tracker reports a fix-less GGA, so remoteId/RSSI (not
        // remoteFix) prove the pairing/tracking data path worked end to end.
        assertNotNull(provider.telemetry());
        assertEquals("6f036372", provider.telemetry().remoteId());
        assertTrue(provider.telemetry().rssi() < 0, "replayed RSSI should be populated");
        assertEquals("6f036372", provider.selectedRemoteUID());
        assertTrue(provider.isPaired());

        // The combined scan auto-pairs tracker that respond on the channel
        // sweep, so selecting them skips PAIR in favour of a direct channel
        // switch. Either path must end in successful tracking.
        boolean pairedBySweep = transport.sent.stream()
                .anyMatch(s -> s.startsWith("C ") && !s.equals("C 434000000 9 3"));
        boolean pairSent = transport.sent.stream().anyMatch(s -> s.startsWith("PAIR 6f036372"));
        assertTrue(pairSent || pairedBySweep,
                "expected a PAIR (or a sweep-upgrade channel switch) for the selected tracker");
        assertTrue(transport.parsedEntries() > 50, "replay log should parse meaningfully");

        provider.requestDisconnect();
        await(() -> provider.state() == TrackerState.DISCONNECTED, 10_000);
    }

    private void await(Supplier<Boolean> condition, long timeoutMs) throws InterruptedException {
        long deadline = System.currentTimeMillis() + timeoutMs;
        while (System.currentTimeMillis() < deadline) {
            if (condition.get()) {
                return;
            }
            Thread.sleep(50);
        }
        throw new AssertionError("Timed out waiting after " + timeoutMs + " ms");
    }
}