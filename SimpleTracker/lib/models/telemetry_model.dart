import 'gps_fix.dart';

/// Aggregated live telemetry for the UI. [remoteId] is null when only a
/// local fix exists (GAP L: the map's local marker works without a remote
/// subscription).
class TelemetryModel {
  final String? remoteId;
  final GpsFix? localFix;
  final GpsFix? remoteFix;
  final int rssi;
  final double? verticalVelocity; // m/s
  final double? distance; // meters
  final double? bearing; // degrees
  final double? elevation; // degrees
  final double? altitudeAgl; // meters above the ground station

  TelemetryModel({
    required this.remoteId,
    required this.localFix,
    required this.remoteFix,
    required this.rssi,
    required this.verticalVelocity,
    required this.distance,
    required this.bearing,
    required this.elevation,
    required this.altitudeAgl,
  });
}
