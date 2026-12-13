package dev.simpletracker.logic.v2;

import dev.simpletracker.model.GpsFix;
import dev.simpletracker.model.v2.V2Protocol;

/**
 * Decoded V2 events (spec §6.1). EVT_SEQ is a device event counter, never a
 * CMD SEQ; EVT_OVERFLOW is a resync cue.
 */
public final class V2Events {

    public record Discovered(String uid, int rssi) {}
    public record DiscoveryDone(int count) {}
    public record PairStatus(String uid, int statusCode, int rssi) {}
    public record Telemetry(String uid, int rssi, GpsFix fix) {}
    public record Voltage(String uid, int mv, int rssi) {}
    public record LoraRx(String uid, int rssi, int len, byte[] payload) {}
    public record Offline(String uid, int ageSeconds) {}
    public record Overflow(int dropped, int lastEvtSeq) {}

    private static String uid4(byte[] p, int off) {
        return String.format("%08x", u32(p, off));
    }

    private static long u32(byte[] p, int off) {
        return (p[off] & 0xFFL) | ((p[off + 1] & 0xFFL) << 8)
                | ((p[off + 2] & 0xFFL) << 16) | ((p[off + 3] & 0xFFL) << 24);
    }

    private static int u16(byte[] p, int off) {
        return (p[off] & 0xFF) | ((p[off + 1] & 0xFF) << 8);
    }

    /** Parse one event body (event-id byte already stripped by the session). */
    public static Object parse(int eventId, byte[] p) {
        try {
            return switch (eventId) {
                case V2Protocol.EVT_DISCOVERED ->
                        new Discovered(uid4(p, 0), (byte) p[4]);
                case V2Protocol.EVT_DISCOVERY_DONE ->
                        new DiscoveryDone(p[0] & 0xFF);
                case V2Protocol.EVT_PAIR_STATUS ->
                        new PairStatus(uid4(p, 0), p[4] & 0xFF, (byte) p[5]);
                // spec 6.1: [uid u32][rssi i8][19 B GpsPacket] = 24 B after
                // the ev byte; a wrong length is a device bug, not "no fix"
                case V2Protocol.EVT_TELEMETRY -> p.length != 24 ? null
                        : new Telemetry(uid4(p, 0), (byte) p[4],
                                GpsPacketCodec.decode(p, 5));
                case V2Protocol.EVT_VOLTAGE ->
                        new Voltage(uid4(p, 0), u16(p, 4), (byte) p[6]);
                case V2Protocol.EVT_LORA_RX ->
                        new LoraRx(uid4(p, 0), (byte) p[4], p[5] & 0xFF,
                                java.util.Arrays.copyOfRange(p, 6, 6 + (p[5] & 0xFF)));
                case V2Protocol.EVT_OFFLINE ->
                        new Offline(uid4(p, 0), u16(p, 4));
                case V2Protocol.EVT_OVERFLOW ->
                        new Overflow(u16(p, 0), u16(p, 2));
                // [19 B GpsPacket] after the ev byte; wrong length = drop
                case V2Protocol.EVT_LOCAL_FIX -> p.length != 19 ? null
                        : GpsPacketCodec.decode(p, 0);
                default -> null;
            };
        } catch (RuntimeException e) {
            return null;  // malformed event: drop silently (mirrors the device)
        }
    }

    private V2Events() {}
}
