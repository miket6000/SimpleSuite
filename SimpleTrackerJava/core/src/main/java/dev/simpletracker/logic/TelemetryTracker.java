package dev.simpletracker.logic;

import dev.simpletracker.model.GpsFix;
import dev.simpletracker.model.TelemetryModel;
import dev.simpletracker.model.TrackerData.LocalResponse;
import dev.simpletracker.model.TrackerData.RemoteResponse;
import dev.simpletracker.model.TrackerData.RemoteUIDResponse;

import java.time.Duration;
import java.time.Instant;

/**
 * Derives live telemetry from local and remote GPS updates and detects when the
 * remote tracker goes offline. Ported from {@code lib/logic/telemetry_tracker.dart}.
 */
public final class TelemetryTracker {

    private static final int OFFLINE_THRESHOLD = 3;   // identical responses before offline
    private static final int ONLINE_TIMEOUT_SECONDS = 5;

    private GpsFix remoteFix;
    private GpsFix localFix;
    private GpsFix lastRemoteFix;
    private String remoteId;
    private int rssi;
    private TelemetryModel latest;
    private boolean lastPacketHadFix;

    private String lastRemoteResponse;
    private int identicalResponseCount;
    private Instant lastUniqueRemotePacketTime;

    public synchronized TelemetryModel telemetry() {
        return latest;
    }

    public synchronized GpsFix remoteFix() {
        return remoteFix;
    }

    public synchronized GpsFix localFix() {
        return localFix;
    }

    public synchronized boolean lastPacketHadFix() {
        return lastPacketHadFix;
    }

    public synchronized Instant lastUniqueRemotePacketTime() {
        return lastUniqueRemotePacketTime;
    }

    /**
     * True if the remote tracker is currently online (receiving new responses).
     * False if we've seen the same response repeated too many times, haven't
     * received any packets yet, or the last unique packet is older than 5 s.
     */
    public synchronized boolean isRemoteOnline() {
        if (lastRemoteResponse == null) {
            return false;
        }
        if (identicalResponseCount >= OFFLINE_THRESHOLD) {
            return false;
        }
        if (lastUniqueRemotePacketTime != null
                && Duration.between(lastUniqueRemotePacketTime, Instant.now()).getSeconds()
                        > ONLINE_TIMEOUT_SECONDS) {
            return false;
        }
        return true;
    }

    public synchronized void updateRemoteUid(RemoteUIDResponse data) {
        remoteId = data.remoteId();
        rssi = data.rssi();
        // No GPS fix in this packet, but rebuild telemetry so RSSI updates in the UI.
        if (remoteFix != null) {
            updateTelemetry();
        }
    }

    /** Track whether we're getting new remote responses or seeing duplicates. */
    private void trackRemoteResponse(RemoteResponse data) {
        GpsFix fix = data.fix();
        String responseHash = data.remoteId() + "|" + fix.latitude() + "|" + fix.longitude()
                + "|" + fix.altitude() + "|" + fix.timestamp() + "|" + data.rssi();

        if (responseHash.equals(lastRemoteResponse)) {
            identicalResponseCount++;
        } else {
            lastRemoteResponse = responseHash;
            identicalResponseCount = 0;
            lastUniqueRemotePacketTime = Instant.now();
        }
    }

    public synchronized void updateRemote(RemoteResponse data) {
        // Track response freshness
        trackRemoteResponse(data);

        // Always update RSSI/ID
        remoteId = data.remoteId();
        rssi = data.rssi();

        boolean hasFix = Boolean.TRUE.equals(data.fix().hasFix());
        lastPacketHadFix = hasFix;
        if (hasFix) {
            lastRemoteFix = remoteFix;
            remoteFix = data.fix();
        }

        updateTelemetry();
    }

    public synchronized void updateLocal(LocalResponse data) {
        localFix = data.fix();
        updateTelemetry();
    }

    /** Reset remote tracking state (called on disconnect). */
    public synchronized void resetRemoteTracking() {
        lastRemoteResponse = null;
        identicalResponseCount = 0;
        lastUniqueRemotePacketTime = null;
    }

    private void updateTelemetry() {
        if (remoteId == null) {
            latest = null;
            return;
        }

        Double verticalVelocity = null;
        Double distance = null;
        Double bearing = null;
        Double elevation = null;

        if (remoteFix != null && lastRemoteFix != null) {
            long dtMs = 0;
            if (remoteFix.timestamp() != null) {
                Instant base = lastRemoteFix.timestamp() != null
                        ? lastRemoteFix.timestamp()
                        : Instant.EPOCH;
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