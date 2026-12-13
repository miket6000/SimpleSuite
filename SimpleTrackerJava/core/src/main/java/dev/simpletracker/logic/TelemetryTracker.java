package dev.simpletracker.logic;

import dev.simpletracker.model.GpsFix;
import dev.simpletracker.model.TelemetryModel;

import java.time.Duration;
import java.time.Instant;

/**
 * Derives live telemetry from remote EVT_TELEMETRY updates and the local
 * EVT_LOCAL_FIX stream (Phase 6.3 event renders). The v1 duplicate-response
 * offline heuristic is replaced by the firmware's EVT_OFFLINE event.
 */
public final class TelemetryTracker {

    private static final long OFFLINE_AFTER_MS = 10_000;  // firmware EVT_OFFLINE cadence

    private GpsFix remoteFix;
    private GpsFix lastRemoteFix;
    private GpsFix localFix;
    private String remoteId;
    private int rssi;
    private TelemetryModel latest;
    private boolean lastPacketHadFix;
    private Instant lastRemotePacket;
    private boolean remoteOnline;

    public synchronized TelemetryModel telemetry() { return latest; }
    public synchronized GpsFix remoteFix() { return remoteFix; }
    public synchronized GpsFix localFix() { return localFix; }
    public synchronized boolean lastPacketHadFix() { return lastPacketHadFix; }
    public synchronized Instant lastRemotePacketTime() { return lastRemotePacket; }
    public synchronized boolean isRemoteOnline() { return remoteOnline; }

    /** EVT_TELEMETRY render (spec §6.1): [uid][rssi][19 B packet]. */
    public synchronized void updateRemote(GpsFix fix, int rssi, String uid) {
        remoteId = uid;
        this.rssi = rssi;
        boolean hasFix = Boolean.TRUE.equals(fix.hasFix());
        lastPacketHadFix = hasFix;
        if (hasFix) {
            lastRemoteFix = remoteFix;
            remoteFix = fix;
        }
        lastRemotePacket = Instant.now();
        remoteOnline = true;
        updateTelemetry();
    }

    /** EVT_OFFLINE render: the firmware decides (10 s silence). */
    public synchronized void markOffline() {
        remoteOnline = false;
        updateTelemetry();
    }

    /** EVT_LOCAL_FIX render. */
    public synchronized void setLocalFix(GpsFix fix) {
        localFix = fix;
        updateTelemetry();
    }

    /** Reset remote tracking state (called on disconnect). */
    public synchronized void resetRemoteTracking() {
        remoteFix = null;
        lastRemoteFix = null;
        remoteId = null;
        remoteOnline = false;
        updateTelemetry();
    }

    private void updateTelemetry() {
        if (remoteId == null && localFix == null) {
            latest = null;
            return;
        }
        // GAP L: a lone local fix must still surface - the map's local
        // marker reads telemetry().localFix() and the firmware streams it
        // (EVT_LOCAL_FIX) with or without a remote subscription

        Double verticalVelocity = null;
        Double distance = null;
        Double bearing = null;
        Double elevation = null;

        if (remoteFix != null && lastRemoteFix != null) {
            long dtMs = 0;
            if (remoteFix.timestamp() != null) {
                Instant base = lastRemoteFix.timestamp() != null
                        ? lastRemoteFix.timestamp() : Instant.EPOCH;
                dtMs = Duration.between(base, remoteFix.timestamp()).toMillis();
            }
            double dt = dtMs / 1000.0;
            double dz = (remoteFix.altitude() != null ? remoteFix.altitude() : 0)
                    - (lastRemoteFix.altitude() != null ? lastRemoteFix.altitude() : 0);
            verticalVelocity = dt > 0 ? dz / dt : 0;
        }

        if (localFix != null && remoteFix != null) {
            distance = GeoUtils.distanceBetween(
                    localFix.latitude(), localFix.longitude(),
                    remoteFix.latitude(), remoteFix.longitude());
            bearing = GeoUtils.bearingBetween(
                    localFix.latitude(), localFix.longitude(),
                    remoteFix.latitude(), remoteFix.longitude());
            elevation = GeoUtils.elevationBetween(
                    remoteFix.altitude(), localFix.altitude(), distance);
        }

        latest = new TelemetryModel(remoteId, localFix, remoteFix, rssi,
                verticalVelocity, distance, bearing, elevation);
    }
}
