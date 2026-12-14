import '../../models/gps_fix.dart';

/// GpsPacket_t decode (spec §10 / GPS_BINARY_PACKET.md): 19 bytes,
/// little-endian, packed.
///
/// Port of SimpleTrackerJava `core/.../logic/v2/GpsPacketCodec.java`.
abstract final class GpsPacketCodec {
  static const int size = 19;

  /// Decode a packet at [offset] inside [pkt]; a short packet decodes to
  /// [GpsFix.empty].
  static GpsFix decode(List<int> pkt, [int offset = 0]) {
    if (pkt.length < offset + size) return GpsFix.empty();
    final timeS = _le32s(pkt, offset);
    final lat = _le32s(pkt, offset + 4);
    final lon = _le32s(pkt, offset + 8);
    final alt = _le16s(pkt, offset + 12);
    final sats = pkt[offset + 16] & 0xFF;
    final flags = pkt[offset + 18] & 0xFF;
    final fixQuality = flags & 0x07;

    return GpsFix(
      hasFix: fixQuality > 0,
      timestamp: _timeOfDay(timeS),
      latitude: _ddmmToDegrees(lat),
      longitude: _ddmmToDegrees(lon),
      altitude: alt.toDouble(),
      numSatellites: sats,
    );
    // hdop (offset 17, ×10) and geoid (offset 14, decimetres) are carried in
    // TelemetryModel by callers that need them (GpsFix keeps the core set).
  }

  /// ddmm.mmmmm × 100 000, sign = hemisphere (+ = N / E). Mirrors the
  /// spec §10 decode: trunc(lat / 1e5 / 100) + ((lat / 1e5) % 100
  /// + (lat % 1e5) / 1e5) / 60 — all-integer division.
  static double _ddmmToDegrees(int raw) {
    final negative = raw < 0;
    final mag = negative ? -raw : raw;
    final degrees = (mag ~/ 100000) ~/ 100;
    final intMinutes = (mag ~/ 100000) % 100;
    final fracMinutes = (mag % 100000) / 1e5;
    final deg = degrees + (intMinutes + fracMinutes) / 60.0;
    return negative ? -deg : deg;
  }

  static DateTime _timeOfDay(int seconds) {
    // Dart % on ints is floor-mod semantics — same as Java Math.floorMod.
    final s = seconds % 86400;
    final now = DateTime.now().toUtc();
    final midnight = DateTime.utc(now.year, now.month, now.day);
    return midnight.add(Duration(seconds: s));
  }

  /// Unsigned little-endian u32.
  static int _le32(List<int> b, int off) {
    return (b[off] & 0xFF) |
        ((b[off + 1] & 0xFF) << 8) |
        ((b[off + 2] & 0xFF) << 16) |
        ((b[off + 3] & 0xFF) << 24);
  }

  /// Little-endian u32 reinterpreted as signed i32 (Java `(int)` cast).
  static int _le32s(List<int> b, int off) {
    final v = _le32(b, off);
    return v >= 0x80000000 ? v - 0x100000000 : v;
  }

  /// Little-endian u16 reinterpreted as signed i16 (Java `(short)` cast).
  static int _le16s(List<int> b, int off) {
    final v = (b[off] & 0xFF) | ((b[off + 1] & 0xFF) << 8);
    return v >= 0x8000 ? v - 0x10000 : v;
  }
}
