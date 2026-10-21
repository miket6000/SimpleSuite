package dev.simpletracker.logic;

import dev.simpletracker.model.GpsFix;
import dev.simpletracker.model.TrackerData.LocalResponse;
import dev.simpletracker.model.TrackerData.RemoteResponse;
import dev.simpletracker.model.TrackerData.RemoteUIDResponse;
import org.junit.jupiter.api.Test;

import java.time.Instant;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

class TelemetryTrackerTest {

    private static GpsFix fix(double lat, double lon, Double altitude, Instant timestamp) {
        return new GpsFix(true, timestamp, lat, lon, altitude, 8);
    }

    private static GpsFix fix(Double altitude, Instant timestamp) {
        return fix(48.0, 2.0, altitude, timestamp);
    }

    @Test
    void startsWithNoTelemetry() {
        TelemetryTracker t = new TelemetryTracker();
        assertNull(t.telemetry());
        assertFalse(t.isRemoteOnline());
    }

    @Test
    void keepsTelemetryNullWithoutARemoteDevice() {
        // Flutter/Dart behaviour: _updateTelemetry() returns null while _remoteId
        // is unset, so no telemetry exists until a remote is selected.
        TelemetryTracker t = new TelemetryTracker();
        t.updateLocal(new LocalResponse(new GpsFix(true, null, 48.1372, 11.5755, null, 8)));
        assertNull(t.telemetry());
    }

    @Test
    void buildsTelemetryAfterRemoteAndLocalUpdates() {
        TelemetryTracker t = new TelemetryTracker();
        Instant t0 = Instant.parse("2026-01-01T00:00:00Z");

        t.updateRemote(new RemoteResponse("A1B2C3D4",
                fix(48.0, 2.0, 500.0, t0), -40));
        t.updateLocal(new LocalResponse(new GpsFix(true, t0, 48.0, 2.0, 100.0, 8)));

        var m = t.telemetry();
        assertEquals("A1B2C3D4", m.remoteId());
        assertEquals(-40, m.rssi());
        assertEquals(0.0, m.distance(), 1e-5); // same spot
        assertEquals(0.0, m.bearing(), 1e-5);
        // faithful Dart behaviour: elevation = atan2(localAlt - remoteAlt, dist)
        assertEquals(-90.0, m.elevation(), 1e-5);
    }

    @Test
    void derivesVerticalVelocityFromTwoFixes() {
        TelemetryTracker t = new TelemetryTracker();
        Instant base = Instant.parse("2026-01-01T00:00:00Z");

        t.updateRemote(new RemoteResponse("A1B2C3D4", fix(500.0, base), -40));
        t.updateRemote(new RemoteResponse("A1B2C3D4",
                fix(600.0, base.plusSeconds(10)), -40));

        assertEquals(10.0, t.telemetry().verticalVelocity(), 1e-5); // 100m / 10s
    }

    @Test
    void marksRemoteOfflineAfterThreeIdenticalDuplicates() {
        TelemetryTracker t = new TelemetryTracker();
        GpsFix s = fix(48.0, 2.0, 500.0, null);

        t.updateRemote(new RemoteResponse("A1B2C3D4", s, -40));
        assertTrue(t.isRemoteOnline());

        t.updateRemote(new RemoteResponse("A1B2C3D4", s, -40));
        t.updateRemote(new RemoteResponse("A1B2C3D4", s, -40));
        assertTrue(t.isRemoteOnline()); // only 2 duplicates so far

        t.updateRemote(new RemoteResponse("A1B2C3D4", s, -40));
        assertFalse(t.isRemoteOnline());
    }

    @Test
    void genuinelyNewResponseFlipsTrackerBackOnline() {
        TelemetryTracker t = new TelemetryTracker();
        t.updateRemote(new RemoteResponse("A1B2C3D4", fix(48.0, 2.0, null, null), -40));
        t.updateRemote(new RemoteResponse("A1B2C3D4", fix(48.0, 2.0, null, null), -40));
        t.updateRemote(new RemoteResponse("A1B2C3D4", fix(48.0, 2.0, null, null), -40));
        t.updateRemote(new RemoteResponse("A1B2C3D4", fix(48.0, 2.0, null, null), -40));
        assertFalse(t.isRemoteOnline());

        t.updateRemote(new RemoteResponse("A1B2C3D4", fix(48.0, 2.0, 999.0, null), -40));
        assertTrue(t.isRemoteOnline());
    }

    @Test
    void keepsLastFixWhenUidOnlyPacketArrives() {
        TelemetryTracker t = new TelemetryTracker();
        t.updateRemote(new RemoteResponse("A1B2C3D4", fix(48.0, 2.0, 500.0, null), -40));
        t.updateRemoteUid(new RemoteUIDResponse("A1B2C3D4", -25));
        assertEquals(500.0, t.telemetry().remoteFix().altitude());
        assertEquals(-25, t.telemetry().rssi());
    }

    @Test
    void resetRemoteTrackingClearsOnlineState() {
        TelemetryTracker t = new TelemetryTracker();
        t.updateRemote(new RemoteResponse("A1B2C3D4", fix(48.0, 2.0, null, null), -40));
        assertTrue(t.isRemoteOnline());
        t.resetRemoteTracking();
        assertFalse(t.isRemoteOnline());
    }
}