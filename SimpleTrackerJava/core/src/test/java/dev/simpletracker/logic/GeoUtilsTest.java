package dev.simpletracker.logic;

import org.junit.jupiter.api.Test;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNull;

class GeoUtilsTest {

    @Test
    void computesKnownGreatCircleDistance() {
        // Paris -> Berlin is roughly 878 km
        Double d = GeoUtils.distanceBetween(48.8566, 2.3522, 52.52, 13.405);
        assertEquals(878000.0, d, 5000);
    }

    @Test
    void returnsNullForMissingInputs() {
        assertNull(GeoUtils.distanceBetween(null, 2.0, 52.0, 13.0));
        assertNull(GeoUtils.bearingBetween(1.0, 2.0, null, 4.0));
        assertNull(GeoUtils.elevationBetween(1.0, 2.0, null));
    }

    @Test
    void bearsDueNorthOnSameMeridian() {
        assertEquals(0.0, GeoUtils.bearingBetween(48.0, 0.0, 52.0, 0.0), 0.5);
    }

    @Test
    void bearsDueEastOnSameParallel() {
        assertEquals(90.0, GeoUtils.bearingBetween(0.0, 0.0, 0.0, 10.0), 0.5);
    }

    @Test
    void normalizesBearingInto0To360() {
        // heading due west from the prime meridian is 270
        assertEquals(270.0, GeoUtils.bearingBetween(0.0, 0.0, 0.0, -0.5), 0.00001);
    }

    @Test
    void computesElevationAngle() {
        // local at 0 m, remote at 1000 m, 1000 m away -> 45 deg
        assertEquals(45.0, GeoUtils.elevationBetween(0.0, 1000.0, 1000.0), 0.5);
    }

    @Test
    void mapsBearingsToCompassDirections() {
        assertEquals("N", GeoUtils.bearingToCompass(0.0));
        assertEquals("E", GeoUtils.bearingToCompass(90.0));
        assertEquals("S", GeoUtils.bearingToCompass(180.0));
        assertEquals("W", GeoUtils.bearingToCompass(270.0));
        assertEquals("N", GeoUtils.bearingToCompass(359.0));
        assertNull(GeoUtils.bearingToCompass(null));
    }
}