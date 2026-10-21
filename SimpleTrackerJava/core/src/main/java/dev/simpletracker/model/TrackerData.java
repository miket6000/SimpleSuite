package dev.simpletracker.model;

import java.util.List;

/**
 * Strongly-typed serial command responses. Mirrors the same classes as the
 * Flutter app's {@code models/tracker_data.dart}. A value flow through the
 * {@code SerialHandler} parser and are matched downstream with
 * {@code instanceof}.
 */
public final class TrackerData {

    private TrackerData() {
    }

    public record LocalResponse(GpsFix fix) {
    }

    public record RemoteResponse(String remoteId, GpsFix fix, int rssi) {
    }

    public record RemoteUIDResponse(String remoteId, int rssi) {
    }

    /** A single entry from a SCAN/D discovery cycle (raw parse result). */
    public record ScanResult(String uid, int rssi) {
    }

    /** Discovery not started (D returns NONE). */
    public record DiscoveryNoneResponse() {
    }

    /** Discovery in progress (D returns WAIT [count]). */
    public record DiscoveryWaitResponse(int count) {
    }

    /** Discovery complete (D returns [count] [uid1],[rssi1] ...). */
    public record DiscoveryCompleteResponse(int count, List<ScanResult> devices) {
    }

    /** PAIR ACK received via R command. */
    public record PairAckResponse(String remoteId) {
    }

    /** Voltage response received via R command. */
    public record VoltageResponse(String remoteId, int millivolts) {
    }

    /** UID response from the UID command. */
    public record UidResponse(String uid) {
    }

    public record SettingResponse(String key, int value) {
    }

    public record CommandStatus(String response) {
    }

    public record UnknownResponse(String raw) {
    }
}