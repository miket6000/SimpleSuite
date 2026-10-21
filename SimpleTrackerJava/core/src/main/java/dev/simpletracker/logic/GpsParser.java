package dev.simpletracker.logic;

import dev.simpletracker.model.GpsFix;

import java.time.Instant;
import java.time.OffsetDateTime;
import java.time.ZoneOffset;

/**
 * Parses NMEA GGA sentences into {@link GpsFix} objects, including XOR
 * checksum validation. Ported from {@code lib/logic/gps_parser.dart}.
 */
public final class GpsParser {

    private GpsParser() {
    }

    /**
     * Parse a {@code $GPGGA} (or {@code $GNGGA}) sentence.
     *
     * @param sentence   a complete NMEA sentence
     * @param defaultFix fallback field values used when parsing fails
     * @return a {@link GpsFix}, or null if the sentence is not a valid GGA
     */
    public static GpsFix parseGga(String sentence, GpsFix defaultFix) {
        if (sentence == null
                || !sentence.startsWith("$")
                || !sentence.contains("*")
                || !sentence.contains("GGA")) {
            return null;
        }

        int checksumIndex = sentence.indexOf('*');
        String withoutDollar = sentence.substring(1, checksumIndex);
        String checksumStr = sentence.substring(checksumIndex + 1).trim();

        // Compute checksum (XOR of bytes between '$' and '*')
        int checksum = 0;
        for (int i = 0; i < withoutDollar.length(); i++) {
            checksum ^= withoutDollar.charAt(i) & 0xFF;
        }

        String expected = Integer.toHexString(checksum).toUpperCase();
        if (expected.length() < 2) {
            expected = "0" + expected;
        }
        if (!expected.equals(checksumStr.toUpperCase())) {
            return null; // checksum failed
        }

        String[] parts = withoutDollar.split(",", -1);
        if (parts.length < 10) {
            return null;
        }

        String rawTime = parts[1];
        String rawLat = parts[2];
        String latDir = parts[3];
        String rawLon = parts[4];
        String lonDir = parts[5];
        boolean hasFix;
        try {
            hasFix = Integer.parseInt(parts[6].trim()) > 0;
        } catch (NumberFormatException e) {
            hasFix = false;
        }
        Integer numSatellites;
        try {
            numSatellites = Integer.parseInt(parts[7].trim());
        } catch (NumberFormatException e) {
            numSatellites = defaultFix != null ? defaultFix.numSatellites() : null;
        }
        String rawAlt = parts[9];

        GpsFix fallback = defaultFix != null ? defaultFix : GpsFix.empty();

        // GGA time is HHmmss in UTC; date comes from today (mentioned as known simplification in the app).
        Instant timestamp;
        try {
            int hours = Integer.parseInt(rawTime.substring(0, 2));
            int minutes = Integer.parseInt(rawTime.substring(2, 4));
            int seconds = Integer.parseInt(rawTime.substring(4, 6));
            var now = java.time.LocalDate.now();
            timestamp = OffsetDateTime.of(now.atTime(hours, minutes, seconds), ZoneOffset.UTC)
                    .toInstant();
        } catch (Exception e) {
            timestamp = fallback.timestamp();
        }

        Double lat = parseCoordinate(rawLat, 2, latDir, fallback.latitude());
        Double lon = parseCoordinate(rawLon, 3, lonDir, fallback.longitude());

        Double altitude;
        try {
            altitude = Double.parseDouble(rawAlt.trim());
        } catch (Exception e) {
            altitude = fallback.altitude();
        }

        return new GpsFix(hasFix, timestamp, lat, lon, altitude, numSatellites);
    }

    /**
     * Parse an NMEA coordinate: DDDMM.mmmm (N/S or E/W), of the given integer
     * digits before the decimal point.
     */
    private static Double parseCoordinate(String value, int intDigits, String direction,
                                          Double fallback) {
        try {
            double degreesVal = Double.parseDouble(value.substring(0, intDigits));
            double minutesVal = Double.parseDouble(value.substring(intDigits));
            int sign = "S".equals(direction) || "W".equals(direction) ? -1 : 1;
            return sign * (degreesVal + minutesVal / 60.0);
        } catch (Exception e) {
            return fallback;
        }
    }

    /** Parse with no fallback (single-arg convenience). */
    public static GpsFix parseGga(String sentence) {
        return parseGga(sentence, null);
    }
}