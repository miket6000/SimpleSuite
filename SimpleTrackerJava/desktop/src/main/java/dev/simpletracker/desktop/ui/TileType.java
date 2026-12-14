package dev.simpletracker.desktop.ui;

import dev.simpletracker.model.GpsFix;
import dev.simpletracker.model.TelemetryModel;

import java.util.ArrayList;
import java.util.List;
import java.util.Optional;
import java.util.function.BiConsumer;

/**
 * Catalog of tile types the user can place on the Overview grid. The list
 * order also defines the default layout order. Each type knows how to render
 * its value/good state from a provider snapshot.
 */
public record TileType(String key, String title, String unit,
                       BiConsumer<DataTile, TileContext> updater) {

    private static final String NO_DATA = "\u2014";

    private static final List<TileType> ALL = List.of(
            new TileType("fix", "Fix", null, TileType::updateFix),
            new TileType("satellites", "Satellites", null, TileType::updateSatellites),
            new TileType("latitude", "Latitude", "\u00b0", TileType::updateLatitude),
            new TileType("longitude", "Longitude", "\u00b0", TileType::updateLongitude),
            new TileType("altitude", "Altitude", "m", TileType::updateAltitude),
            new TileType("distance", "Distance", "m", TileType::updateDistance),
            new TileType("bearing", "Bearing", "\u00b0", TileType::updateBearing),
            new TileType("elevation", "Elevation", "\u00b0", TileType::updateElevation),
            new TileType("vertical_velocity", "Vertical Velocity", "m/s", TileType::updateVerticalVelocity),
            new TileType("rssi", "RSSI", "dBm", TileType::updateRssi),
            new TileType("packet_age", "Packet Age", "s", TileType::updatePacketAge),
            new TileType("remote_online", "Remote Online", null, TileType::updateRemoteOnline));

    /** All placeable tile types, in default-layout order. */
    public static List<TileType> all() {
        return ALL;
    }

    /** Keys in default-layout order (used to build the default layout). */
    public static List<String> keysInDefaultOrder() {
        List<String> keys = new ArrayList<>();
        for (TileType type : ALL) {
            keys.add(type.key());
        }
        return keys;
    }

    /** Look up a type by its layout key. */
    public static Optional<TileType> byKey(String key) {
        for (TileType type : ALL) {
            if (type.key().equals(key)) {
                return Optional.of(type);
            }
        }
        return Optional.empty();
    }

    // ------------------------------------------------------------- updaters

    private static void updateFix(DataTile tile, TileContext c) {
        boolean hasFix = c.hasRemoteFix();
        tile.setGood(hasFix);
        tile.setValue(hasFix ? "GPS FIX" : (c.connected() ? "NO FIX" : "OFFLINE"));
    }

    private static void updateSatellites(DataTile tile, TileContext c) {
        GpsFix fix = c.remoteFix();
        tile.setValue(fix != null && fix.numSatellites() != null
                ? String.valueOf(fix.numSatellites()) : NO_DATA);
    }

    private static void updateLatitude(DataTile tile, TileContext c) {
        tile.setValue(formatLat(c.remoteFix() != null ? c.remoteFix().latitude() : null));
    }

    private static void updateLongitude(DataTile tile, TileContext c) {
        tile.setValue(formatLon(c.remoteFix() != null ? c.remoteFix().longitude() : null));
    }

    private static void updateAltitude(DataTile tile, TileContext c) {
        GpsFix fix = c.remoteFix();
        tile.setValue(fix != null && fix.altitude() != null
                ? String.format("%.1f", fix.altitude()) : NO_DATA);
    }

    private static void updateDistance(DataTile tile, TileContext c) {
        TelemetryModel m = c.telemetry();
        tile.setValue(m != null && m.distance() != null
                ? String.format("%.0f", m.distance()) : NO_DATA);
    }

    private static void updateBearing(DataTile tile, TileContext c) {
        TelemetryModel m = c.telemetry();
        tile.setValue(m != null && m.bearing() != null
                ? String.format("%.0f\u00b0", m.bearing()) : NO_DATA);
    }

    private static void updateElevation(DataTile tile, TileContext c) {
        TelemetryModel m = c.telemetry();
        tile.setValue(m != null && m.elevation() != null
                ? String.format("%.1f\u00b0", m.elevation()) : NO_DATA);
    }

    private static void updateVerticalVelocity(DataTile tile, TileContext c) {
        TelemetryModel m = c.telemetry();
        tile.setValue(m != null && m.verticalVelocity() != null
                ? String.format("%.1f", m.verticalVelocity()) : NO_DATA);
    }

    private static void updateRssi(DataTile tile, TileContext c) {
        TelemetryModel m = c.telemetry();
        tile.setValue(m != null ? m.rssi() + " dBm" : NO_DATA);
    }

    private static void updatePacketAge(DataTile tile, TileContext c) {
        Double age = c.lastPacketAge();
        tile.setValue(age != null ? String.format("%.1f", age) : NO_DATA);
        tile.setGood(age == null || age < 10);
    }

    private static void updateRemoteOnline(DataTile tile, TileContext c) {
        boolean online = c.remoteOnline();
        tile.setValue(online ? "ONLINE" : "OFFLINE");
        tile.setGood(online);
    }

    // ------------------------------------------------------------- helpers

    private static String formatLat(Double lat) {
        if (lat == null) {
            return NO_DATA;
        }
        return String.format("%.5f\u00b0 %s", Math.abs(lat), lat < 0 ? "S" : "N");
    }

    private static String formatLon(Double lon) {
        if (lon == null) {
            return NO_DATA;
        }
        return String.format("%.5f\u00b0 %s", Math.abs(lon), lon < 0 ? "W" : "E");
    }
}
