import 'package:flutter_test/flutter_test.dart';
import 'package:gps_tracker/logic/v2/gps_packet_codec.dart';
import 'package:gps_tracker/models/gps_fix.dart';

/// §10 decode checks against the firmware's GPS_BINARY_PACKET format.
/// Port of the Java GpsPacketCodecTest.
List<int> _le32(int v) =>
    [v & 0xFF, (v >> 8) & 0xFF, (v >> 16) & 0xFF, (v >> 24) & 0xFF];

List<int> _le16(int v) => [v & 0xFF, (v >> 8) & 0xFF];

/// 12:35:19, 48°07.038'N (4807.03800 × 1e5 = 480703800), 011°31.000'E,
/// alt 545 m, geoid 469 dm, 8 sats, hdop 0.9, fix 1.
List<int> packet(int timeS, int lat, int lon, int alt, int geoid, int sats,
        int hdop, int flags) =>
    [
      ..._le32(timeS),
      ..._le32(lat),
      ..._le32(lon),
      ..._le16(alt),
      ..._le16(geoid),
      sats,
      hdop,
      flags,
    ];

void main() {
  test('decode north/east', () {
    final f = GpsPacketCodec.decode(packet(45119, 480703800, 113100000, 545, 469, 8, 9, 1));
    expect(f.hasFix, isTrue);
    expect(f.latitude, closeTo(48 + 7.038 / 60.0, 1e-6));
    expect(f.longitude, closeTo(11 + 31.0 / 60.0, 1e-6));
    expect(f.altitude, 545.0);
    expect(f.numSatellites, 8);
  });

  test('decode south/west is negative', () {
    final f = GpsPacketCodec.decode(packet(45119, -480703800, -113100000, 545, 469, 8, 9, 1));
    expect(f.latitude, closeTo(-(48 + 7.038 / 60.0), 1e-6));
    expect(f.longitude, closeTo(-(11 + 31.0 / 60.0), 1e-6));
  });

  test('decode no fix has flag zero', () {
    final f = GpsPacketCodec.decode(packet(0, 0, 0, 0, 0, 0, 0, 0));
    expect(f.hasFix, isFalse);
  });

  test('decode short packet is empty', () {
    expect(GpsPacketCodec.decode(List.filled(10, 0)), GpsFix.empty());
  });

  test('decode time of day is UTC wall clock', () {
    // 45119 s = 12:31:59 — the timestamp is today's UTC wall clock + s
    final f = GpsPacketCodec.decode(packet(45119, 480703800, 113100000, 545, 469, 8, 9, 1));
    final utc = f.timestamp!.toUtc();
    expect(utc.hour, 12);
    expect(utc.minute, 31);
    expect(utc.second, 59);
  });

  test('decode time of day floorMods a negative (top-bit-set) i32', () {
    // Java: (int) le32 → signed i32, Math.floorMod(s, 86400).
    // 0x80000000 = -2147483648; floorMod → 74752 s = 20:45:52 UTC.
    // (Regression for the G1 gate finding: time_s must read signed.)
    final f = GpsPacketCodec.decode(packet(0x80000000, 480703800, 113100000, 545, 469, 8, 9, 1));
    final utc = f.timestamp!.toUtc();
    expect(utc.hour, 20);
    expect(utc.minute, 45);
    expect(utc.second, 52);
  });
}
