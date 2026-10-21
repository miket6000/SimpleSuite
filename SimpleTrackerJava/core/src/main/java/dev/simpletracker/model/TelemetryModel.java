package dev.simpletracker.model;

/** Aggregated live telemetry for the UI. */
public record TelemetryModel(
        String remoteId,
        GpsFix localFix,
        GpsFix remoteFix,
        int rssi,
        Double verticalVelocity, // m/s
        Double distance,         // meters
        Double bearing,          // degrees
        Double elevation) {      // degrees
}