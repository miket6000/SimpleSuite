package dev.simpletracker.model;

import java.time.Instant;

/**
 * A single GPS fix parsed from an NMEA GGA sentence.
 * All fields are nullable: a fix may lack timed/located data.
 */
public record GpsFix(
        Boolean hasFix,
        Instant timestamp,
        Double latitude,
        Double longitude,
        Double altitude,
        Integer numSatellites) {

    public static GpsFix empty() {
        return new GpsFix(null, null, null, null, null, null);
    }
}