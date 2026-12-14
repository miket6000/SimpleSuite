package dev.simpletracker.desktop.ui;

import dev.simpletracker.model.GpsFix;
import dev.simpletracker.model.TelemetryModel;
import dev.simpletracker.state.TrackerProvider;

/**
 * Immutable per-refresh snapshot of provider state, handed to every tile
 * updater. Read on the FX thread exactly like the old refresh() did.
 */
public record TileContext(
        boolean connected,
        TelemetryModel telemetry,
        GpsFix remoteFix,
        Double lastPacketAge,
        boolean remoteOnline) {

    static TileContext snapshot(TrackerProvider provider) {
        TelemetryModel telemetry = provider.telemetry();
        return new TileContext(
                provider.isConnected(),
                telemetry,
                telemetry != null ? telemetry.remoteFix() : null,
                provider.lastPacketAge(),
                provider.isRemoteOnline());
    }

    /** True when the remote has a located fix (independent of any UI state). */
    boolean hasRemoteFix() {
        return connected && remoteFix != null && Boolean.TRUE.equals(remoteFix.hasFix())
                && remoteFix.latitude() != null && remoteFix.longitude() != null;
    }
}
