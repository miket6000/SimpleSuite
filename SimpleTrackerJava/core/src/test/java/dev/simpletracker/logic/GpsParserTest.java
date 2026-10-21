package dev.simpletracker.logic;

import dev.simpletracker.model.GpsFix;
import org.junit.jupiter.api.Test;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

class GpsParserTest {

    private static final String VALID_GGA =
            "$GPGGA,123519,4807.038,N,01131.000,E,1,08,0.9,545.4,M,46.9,M,,*47";

    @Test
    void parsesValidGGASentenceWithCorrectChecksum() {
        GpsFix fix = GpsParser.parseGga(VALID_GGA);
        assertTrue(fix != null);
        assertEquals(Boolean.TRUE, fix.hasFix());
        assertEquals(48 + 7.038 / 60, fix.latitude(), 0.00001);
        assertEquals(11 + 31.0 / 60, fix.longitude(), 0.00001);
        assertEquals(545.4, fix.altitude(), 0.001);
        assertEquals(8, fix.numSatellites());
        assertTrue(fix.timestamp() != null);
    }

    @Test
    void rejectsSentenceWithBadChecksum() {
        String bad = VALID_GGA.substring(0, VALID_GGA.length() - 2) + "00";
        assertNull(GpsParser.parseGga(bad));
    }

    @Test
    void rejectsNonGGAMalformed() {
        assertNull(GpsParser.parseGga(
                "$GPRMC,123519,A,4807.038,N,01131.000,E,022.4,084.4,230394,003.1,W*6A"));
        assertNull(GpsParser.parseGga("hello world"));
        assertNull(GpsParser.parseGga(""));
    }

    @Test
    void parsesSentenceWithNoFixIndicator() {
        String noFix =
                "$GPGGA,123519,4807.038,N,01131.000,E,0,00,0.9,545.4,M,46.9,M,,*4E";
        GpsFix fix = GpsParser.parseGga(noFix);
        assertTrue(fix != null);
        assertEquals(Boolean.FALSE, fix.hasFix());
        // matches Flutter/Dart: "00" parses to 0
        assertEquals(0, fix.numSatellites());
    }
}