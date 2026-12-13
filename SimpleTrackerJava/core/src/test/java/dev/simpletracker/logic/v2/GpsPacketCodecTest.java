package dev.simpletracker.logic.v2;

import dev.simpletracker.model.GpsFix;
import org.junit.jupiter.api.Test;

import java.time.Instant;

import static org.junit.jupiter.api.Assertions.*;

/** §10 decode checks against the firmware's GPS_BINARY_PACKET format. */
class GpsPacketCodecTest {

    private static byte[] le32(int v) {
        return new byte[]{(byte) v, (byte) (v >> 8), (byte) (v >> 16), (byte) (v >> 24)};
    }

    private static byte[] le16(int v) {
        return new byte[]{(byte) v, (byte) (v >> 8)};
    }

    /** 12:35:19, 48°07.038'N (4807.03800 × 1e5 = 480703800), 011°31.000'E,
     *  alt 545 m, geoid 469 dm, 8 sats, hdop 0.9, fix 1. */
    private static byte[] packet(int timeS, int lat, int lon, int alt,
                                 int geoid, int sats, int hdop, int flags) {
        byte[] out = new byte[19];
        System.arraycopy(le32(timeS), 0, out, 0, 4);
        System.arraycopy(le32(lat), 0, out, 4, 4);
        System.arraycopy(le32(lon), 0, out, 8, 4);
        System.arraycopy(le16(alt), 0, out, 12, 2);
        System.arraycopy(le16(geoid), 0, out, 14, 2);
        out[16] = (byte) sats;
        out[17] = (byte) hdop;
        out[18] = (byte) flags;
        return out;
    }

    @Test
    void decode_northEast() {
        GpsFix f = GpsPacketCodec.decode(packet(45119, 480703800, 113100000, 545, 469, 8, 9, 1));
        assertTrue(f.hasFix());
        assertEquals(48 + 7.038 / 60.0, f.latitude(), 1e-6);
        assertEquals(11 + 31.0 / 60.0, f.longitude(), 1e-6);
        assertEquals(545.0, f.altitude());
        assertEquals(8, f.numSatellites());
    }

    @Test
    void decode_southWestIsNegative() {
        GpsFix f = GpsPacketCodec.decode(packet(45119, -480703800, -113100000, 545, 469, 8, 9, 1));
        assertEquals(-(48 + 7.038 / 60.0), f.latitude(), 1e-6);
        assertEquals(-(11 + 31.0 / 60.0), f.longitude(), 1e-6);
    }

    @Test
    void decode_noFixHasFlagZero() {
        GpsFix f = GpsPacketCodec.decode(packet(0, 0, 0, 0, 0, 0, 0, 0));
        assertFalse(f.hasFix());
    }

    @Test
    void decode_shortPacketIsEmpty() {
        assertEquals(GpsFix.empty(), GpsPacketCodec.decode(new byte[10]));
    }

    @Test
    void decode_timeOfDayIsUtcWallClock() {
        // 45119 s = 12:31:59 — the Instant is today's UTC wall clock + s
        GpsFix f = GpsPacketCodec.decode(packet(45119, 480703800, 113100000, 545, 469, 8, 9, 1));
        Instant i = f.timestamp();
        assertEquals(12, i.atZone(java.time.ZoneOffset.UTC).getHour());
        assertEquals(31, i.atZone(java.time.ZoneOffset.UTC).getMinute());
        assertEquals(59, i.atZone(java.time.ZoneOffset.UTC).getSecond());
    }
}
