/// True when [latitude]/[longitude] describe a real, mappable position.
///
/// A GpsPacket_t decoded before the receiver has a lock carries zeroed
/// coordinates (the firmware memsets the packet and leaves lat/lon at 0 when
/// the NMEA fields are empty), and a module can assert a fix-quality bit
/// before its coordinates are valid. A non-null (0,0) is therefore NOT a
/// position: without this gate a connected-but-unlocked tracker looks like a
/// live fix and centres the map on grey ocean tiles instead of the last
/// recorded lock / NZRA fallback.
bool isValidMapPosition(double? latitude, double? longitude) {
  if (latitude == null || longitude == null) return false;
  if (!latitude.isFinite || !longitude.isFinite) return false;
  if (latitude.abs() > 90 || longitude.abs() > 180) return false;
  if (latitude == 0 && longitude == 0) return false;
  return true;
}

/// A single GPS fix (from NMEA GGA in v1, or the packed GpsPacket_t in v2).
/// All fields are nullable: a fix may lack timed/located data.
class GpsFix {
  final bool? hasFix;
  final DateTime? timestamp;
  final double? latitude;
  final double? longitude;
  final double? altitude;
  final num? numSatellites;

  GpsFix({
    required this.hasFix,
    required this.timestamp,
    required this.latitude,
    required this.longitude,
    required this.altitude,
    required this.numSatellites,
  });

  /// This fix reports a lock AND a usable map position. Use this wherever a
  /// fix would otherwise be treated as "we have a location" — `hasFix` alone
  /// is not enough (see [isValidMapPosition]).
  bool get hasValidPosition =>
      hasFix == true && isValidMapPosition(latitude, longitude);

  factory GpsFix.empty() =>
      GpsFix(hasFix: null, timestamp: null, latitude: null,
          longitude: null, altitude: null, numSatellites: null);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is GpsFix &&
          other.hasFix == hasFix &&
          other.timestamp == timestamp &&
          other.latitude == latitude &&
          other.longitude == longitude &&
          other.altitude == altitude &&
          other.numSatellites == numSatellites;

  @override
  int get hashCode => Object.hash(
      hasFix, timestamp, latitude, longitude, altitude, numSatellites);
}
