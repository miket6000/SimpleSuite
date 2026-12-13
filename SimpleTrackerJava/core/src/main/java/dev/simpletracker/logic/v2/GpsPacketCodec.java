package dev.simpletracker.logic.v2;

import dev.simpletracker.model.GpsFix;

import java.time.Instant;
import java.time.LocalDate;
import java.time.ZoneOffset;

/**
 * GpsPacket_t decode (spec §10 / GPS_BINARY_PACKET.md): 19 bytes,
 * little-endian, packed.
 */
public final class GpsPacketCodec {
    public static final int SIZE = 19;

    public static GpsFix decode(byte[] pkt, int offset) {
        if (pkt == null || pkt.length < offset + SIZE) return GpsFix.empty();
        int timeS = (int) le32(pkt, offset);
        int lat = (int) le32(pkt, offset + 4);
        int lon = (int) le32(pkt, offset + 8);
        int alt = le16s(pkt, offset + 12);
        int geoid = le16s(pkt, offset + 14);
        int sats = pkt[offset + 16] & 0xFF;
        int hdopX10 = pkt[offset + 17] & 0xFF;
        int flags = pkt[offset + 18] & 0xFF;
        int fixQuality = flags & 0x07;

        return new GpsFix(
                fixQuality > 0,
                timeOfDay(timeS),
                ddmmToDegrees(lat, false),
                ddmmToDegrees(lon, true),
                (double) alt,
                sats);
        // hdop = hdopX10 / 10.0 and geoid = geoid / 10.0 are carried in
        // TelemetryModel by callers that need them (GpsFix keeps the core set).
    }

    /** Convenience overload for a standalone 19-byte packet. */
    public static GpsFix decode(byte[] pkt) {
        return decode(pkt, 0);
    }

    /** ddmm.mmmmm × 100 000, sign = hemisphere (+ = N / E). Mirrors the
     *  spec §10 decode: trunc(lat / 1e5 / 100) + ((lat / 1e5) % 100
     *  + (lat % 1e5) / 1e5) / 60 — all-integer division. */
    static double ddmmToDegrees(int raw, boolean longitude) {
        boolean negative = raw < 0;
        int mag = negative ? -raw : raw;
        int degrees = (mag / 100000) / 100;
        int intMinutes = (mag / 100000) % 100;
        double fracMinutes = (mag % 100000) / 1e5;
        double deg = degrees + (intMinutes + fracMinutes) / 60.0;
        return negative ? -deg : deg;
    }

    private static Instant timeOfDay(int seconds) {
        int s = Math.floorMod(seconds, 86400);
        return LocalDate.now(ZoneOffset.UTC).atStartOfDay(ZoneOffset.UTC)
                .toInstant().plusSeconds(s);
    }

    static long le32(byte[] b, int off) {
        return (b[off] & 0xFFL) | ((b[off + 1] & 0xFFL) << 8)
                | ((b[off + 2] & 0xFFL) << 16) | ((b[off + 3] & 0xFFL) << 24);
    }

    static int le16s(byte[] b, int off) {
        int v = (b[off] & 0xFF) | ((b[off + 1] & 0xFF) << 8);
        return (short) v;
    }

    private GpsPacketCodec() {}
}
