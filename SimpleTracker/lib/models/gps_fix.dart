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
