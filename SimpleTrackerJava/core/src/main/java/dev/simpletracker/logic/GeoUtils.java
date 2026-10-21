package dev.simpletracker.logic;

/** Math helpers for geographic distance / bearing / elevation. */
public final class GeoUtils {

    private static final double EARTH_RADIUS_M = 6371000.0;

    private static final String[] COMPASS_DIRECTIONS = {
            "N", "NNE", "NE", "ENE", "E", "ESE", "SE", "SSE",
            "S", "SSW", "SW", "WSW", "W", "WNW", "NW", "NNW"
    };

    private GeoUtils() {
    }

    private static double degreesToRadians(double degrees) {
        return degrees * Math.PI / 180.0;
    }

    private static double radiansToDegrees(double radians) {
        return radians * 180.0 / Math.PI;
    }

    /** Great-circle distance in meters (haversine), or null if any coord is missing. */
    public static Double distanceBetween(Double lat1, Double lon1, Double lat2, Double lon2) {
        if (lat1 == null || lat2 == null || lon1 == null || lon2 == null) {
            return null;
        }
        double dLat = degreesToRadians(lat2 - lat1);
        double dLon = degreesToRadians(lon2 - lon1);
        double a = Math.sin(dLat / 2) * Math.sin(dLat / 2)
                + Math.cos(degreesToRadians(lat1)) * Math.cos(degreesToRadians(lat2))
                * Math.sin(dLon / 2) * Math.sin(dLon / 2);
        double c = 2 * Math.atan2(Math.sqrt(a), Math.sqrt(1 - a));
        return EARTH_RADIUS_M * c;
    }

    /** Initial bearing from point 1 to point 2 in degrees (0-360), or null. */
    public static Double bearingBetween(Double lat1, Double lon1, Double lat2, Double lon2) {
        if (lat1 == null || lat2 == null || lon1 == null || lon2 == null) {
            return null;
        }
        double lat1Rad = degreesToRadians(lat1);
        double lat2Rad = degreesToRadians(lat2);
        double dLon = degreesToRadians(lon2 - lon1);

        double y = Math.sin(dLon) * Math.cos(lat2Rad);
        double x = Math.cos(lat1Rad) * Math.sin(lat2Rad)
                - Math.sin(lat1Rad) * Math.cos(lat2Rad) * Math.cos(dLon);

        double bearing = radiansToDegrees(Math.atan2(y, x));
        return (bearing % 360 + 360) % 360; // normalize to 0-360
    }

    /** Elevation angle (degrees) from alt1 to alt2 over the given ground distance, or null. */
    public static Double elevationBetween(Double alt1, Double alt2, Double distance) {
        if (alt1 == null || alt2 == null || distance == null) {
            return null;
        }
        return radiansToDegrees(Math.atan2(alt2 - alt1, distance));
    }

    /** 16-point compass word for a bearing in degrees, or null. */
    public static String bearingToCompass(Double bearing) {
        if (bearing == null) {
            return null;
        }
        double normalized = (bearing % 360 + 360) % 360;
        int index = (int) Math.floor(normalized / 22.5 + 0.5) % 16;
        return COMPASS_DIRECTIONS[index];
    }
}