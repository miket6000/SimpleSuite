import '../models/gps_fix.dart';
import '../models/telemetry_model.dart';
import 'geo_tools.dart';

/// Derives live telemetry from remote EVT_TELEMETRY updates and the local
/// EVT_LOCAL_FIX stream (Java `TelemetryTracker` parity). The v1
/// duplicate-response offline heuristic is replaced by the firmware's
/// EVT_OFFLINE event (10 s silence, decided device-side).
class TelemetryTracker {
  GpsFix? _remoteFix;
  GpsFix? _lastRemoteFix;
  GpsFix? _localFix;
  String? _remoteId;
  int _rssi = 0;
  TelemetryModel? _latest;
  bool _lastPacketHadFix = false;
  DateTime? _lastRemotePacket;
  DateTime? _prevFixReceipt;    // CR-3: receipt of the PREVIOUS fix (dt)
  DateTime? _fixReceipt;        // CR-3: receipt of the CURRENT fix
  bool _remoteOnline = false;

  TelemetryModel? get telemetry => _latest;
  GpsFix? get remoteFix => _remoteFix;
  GpsFix? get localFix => _localFix;
  bool get lastPacketHadFix => _lastPacketHadFix;
  DateTime? get lastRemotePacketTime => _lastRemotePacket;
  bool get isRemoteOnline => _remoteOnline;

  /// EVT_TELEMETRY render (spec §6.1): [uid][rssi][19 B packet].
  void updateRemote(GpsFix? fix, int rssi, String uid) {
    _remoteId = uid;
    _rssi = rssi;
    final hasFix = fix?.hasFix == true;
    _lastPacketHadFix = hasFix;
    if (hasFix) {
      _lastRemoteFix = _remoteFix;
      _remoteFix = fix;
      // CR-3: time_s no longer travels on air (the compact frame rebuilds
      // it as 0), so dt for the vertical-velocity comes from RECEIPT
      // times (~1 Hz cadence; GPS-time dt was only exact at 2 s cadence).
      _prevFixReceipt = _fixReceipt;
      _fixReceipt = DateTime.now();
    }
    _lastRemotePacket = DateTime.now();
    _remoteOnline = true;
    _updateTelemetry();
  }

  /// EVT_OFFLINE render: the firmware decides (10 s silence).
  void markOffline() {
    _remoteOnline = false;
    _updateTelemetry();
  }

  /// EVT_LOCAL_FIX render.
  void setLocalFix(GpsFix? fix) {
    _localFix = fix;
    _updateTelemetry();
  }

  /// Reset remote tracking state (called on disconnect).
  void resetRemoteTracking() {
    _remoteFix = null;
    _lastRemoteFix = null;
    _remoteId = null;
    _remoteOnline = false;
    _prevFixReceipt = null;
    _fixReceipt = null;
    _updateTelemetry();
  }

  void _updateTelemetry() {
    if (_remoteId == null && _localFix == null) {
      _latest = null;
      return;
    }
    // GAP L: a lone local fix must still surface — the map's local
    // marker reads telemetry.localFix and the firmware streams it
    // (EVT_LOCAL_FIX) with or without a remote subscription.

    double? verticalVelocity;
    double? distance;
    double? bearing;
    double? elevation;
    double? altitudeAgl;

    if (_remoteFix != null && _lastRemoteFix != null) {
      // CR-3: receipt-time dt (time_s no longer travels on air)
      var dtMs = 0;
      final now = _fixReceipt;
      final prev = _prevFixReceipt;
      if (now != null && prev != null) {
        dtMs = now.difference(prev).inMilliseconds;
      }
      final dt = dtMs / 1000.0;
      final dz = (_remoteFix!.altitude ?? 0) - (_lastRemoteFix!.altitude ?? 0);
      verticalVelocity = dt > 0 ? dz / dt : 0;
    }

    if (_localFix != null && _remoteFix != null) {
      distance = distanceBetween(
        _localFix!.latitude,
        _localFix!.longitude,
        _remoteFix!.latitude,
        _remoteFix!.longitude,
      );
      bearing = bearingBetween(
        _localFix!.latitude,
        _localFix!.longitude,
        _remoteFix!.latitude,
        _remoteFix!.longitude,
      );
      elevation = elevationBetween(
        _remoteFix!.altitude,
        _localFix!.altitude,
        distance,
      );
      // AGL = tracker altitude minus the ground station's own altitude
      // (both fix altitudes must exist; a fix without a lock has none).
      final remoteAlt = _remoteFix!.altitude;
      final localAlt = _localFix!.altitude;
      if (remoteAlt != null && localAlt != null) {
        altitudeAgl = remoteAlt - localAlt;
      }
    }

    _latest = TelemetryModel(
      remoteId: _remoteId,
      localFix: _localFix,
      remoteFix: _remoteFix,
      rssi: _rssi,
      verticalVelocity: verticalVelocity,
      distance: distance,
      bearing: bearing,
      elevation: elevation,
      altitudeAgl: altitudeAgl,
    );
  }
}
