import '../models/app_state.dart';
import '../models/gps_fix.dart';
import '../models/telemetry_model.dart';

/// Immutable snapshot of everything the tile renderers read from the
/// provider (Java `TileContext` parity, plus the state/uid fields that
/// back the status-bar-recovery tiles).
final class TileSnapshot {
  final bool connected;
  final TelemetryModel? telemetry;
  final GpsFix? remoteFix;
  final double? lastPacketAge;
  final bool remoteOnline;
  final TrackerState state;
  final String? groundStationUid;
  final String? selectedRemoteUid;

  /// Friendly label for the selected tracker (its assigned name, else the
  /// uid). Preferred by the Remote UID tile when a name exists.
  final String? selectedRemoteLabel;

  const TileSnapshot({
    required this.connected,
    required this.telemetry,
    required this.remoteFix,
    required this.lastPacketAge,
    required this.remoteOnline,
    required this.state,
    required this.groundStationUid,
    required this.selectedRemoteUid,
    this.selectedRemoteLabel,
  });

  /// Java TileContext.hasRemoteFix(): connected && fix located && the fix
  /// reports a positive fix quality. A zeroed (0,0) "no lock yet" fix does
  /// not count as located ([GpsFix.hasValidPosition]).
  bool get hasRemoteFix => connected && remoteFix?.hasValidPosition == true;

  /// Derived connection state (a connected snapshot is IDLE or beyond).
  bool get isConnected => connected;
}

/// Catalog entry for a placeable tile: key, title, unit and the value/good
/// renderers reading a [TileSnapshot]. The list order defines the palette
/// order. Tiles flagged `defaultTile: true` form the default layout (the
/// 12 Java-parity tiles); the rest are optional palette entries carrying
/// information that used to live only in the removed status bar.
final class TileCatalog {
  final String key;
  final String title;
  final String? unit;
  final bool defaultTile;
  final String? Function(TileSnapshot ctx) value;
  final bool? Function(TileSnapshot ctx)? good;

  const TileCatalog(this.key, this.title, this.unit,
      {this.defaultTile = true, required this.value, this.good});

  static const _noData = '—';

  static const all = <TileCatalog>[
    // --- the 12 Java-parity tiles (default layout) ---
    TileCatalog('fix', 'Fix', null, value: _updateFix, good: _fixGood),
    TileCatalog('satellites', 'Satellites', null, value: _updateSatellites),
    TileCatalog('latitude', 'Latitude', '°', value: _updateLatitude),
    TileCatalog('longitude', 'Longitude', '°', value: _updateLongitude),
    TileCatalog('altitude', 'Altitude', 'm', value: _updateAltitude),
    TileCatalog('distance', 'Distance', 'm', value: _updateDistance),
    TileCatalog('bearing', 'Bearing', '°', value: _updateBearing),
    TileCatalog('elevation', 'Elevation', '°', value: _updateElevation),
    TileCatalog('vertical_velocity', 'Vertical Velocity', 'm/s',
        value: _updateVerticalVelocity),
    TileCatalog('rssi', 'RSSI', 'dBm', value: _updateRssi),
    TileCatalog('packet_age', 'Packet Age', 's',
        value: _updatePacketAge, good: _packetAgeGood),
    TileCatalog('remote_online', 'Remote Online', null,
        value: _updateRemoteOnline, good: _onlineGood),
    // --- status-bar recoveries (optional palette entries) ---
    TileCatalog('connection', 'Connection', null,
        defaultTile: false, value: _updateConnection, good: _connectionGood),
    TileCatalog('gs_uid', 'GS UID', null,
        defaultTile: false, value: _updateGsUid),
    TileCatalog('remote_uid', 'Remote UID', null,
        defaultTile: false, value: _updateRemoteUid),
    TileCatalog('local_fix', 'Local Fix', null,
        defaultTile: false, value: _updateLocalFix, good: _localFixGood),
    TileCatalog('local_latitude', 'Local Latitude', '°',
        defaultTile: false, value: _updateLocalLatitude),
    TileCatalog('local_longitude', 'Local Longitude', '°',
        defaultTile: false, value: _updateLocalLongitude),
    TileCatalog('local_altitude', 'Local Altitude', 'm',
        defaultTile: false, value: _updateLocalAltitude),
  ];

  static final Map<String, TileCatalog> _byKey = {
    for (final t in all) t.key: t,
  };

  /// Keys in default-layout order (the 12 Java-parity tiles; the
  /// status-bar-recovery tiles are palette-only).
  static List<String> keysInDefaultOrder() =>
      all.where((t) => t.defaultTile).map((t) => t.key).toList();

  /// Look up a type by its layout key.
  static TileCatalog? byKey(String key) => _byKey[key];

  static bool containsKey(String key) => _byKey.containsKey(key);

  // ------------------------------------------------------------- updaters

  static String? _updateFix(TileSnapshot c) {
    final hasFix = c.hasRemoteFix;
    return hasFix ? 'GPS FIX' : (c.connected ? 'NO FIX' : 'OFFLINE');
  }

  static bool? _fixGood(TileSnapshot c) => c.hasRemoteFix;

  static String? _updateSatellites(TileSnapshot c) {
    final fix = c.remoteFix;
    return fix != null && fix.numSatellites != null
        ? '${fix.numSatellites}'
        : _noData;
  }

  static String? _updateLatitude(TileSnapshot c) => _formatLat(c.remoteFix?.latitude);

  static String? _updateLongitude(TileSnapshot c) =>
      _formatLon(c.remoteFix?.longitude);

  static String? _updateAltitude(TileSnapshot c) {
    final alt = c.remoteFix?.altitude;
    return alt != null ? alt.toStringAsFixed(1) : _noData;
  }

  static String? _updateDistance(TileSnapshot c) {
    final d = c.telemetry?.distance;
    return d != null ? d.toStringAsFixed(0) : _noData;
  }

  static String? _updateBearing(TileSnapshot c) {
    final b = c.telemetry?.bearing;
    return b != null ? '${b.toStringAsFixed(0)}°' : _noData;
  }

  static String? _updateElevation(TileSnapshot c) {
    final e = c.telemetry?.elevation;
    return e != null ? '${e.toStringAsFixed(1)}°' : _noData;
  }

  static String? _updateVerticalVelocity(TileSnapshot c) {
    final v = c.telemetry?.verticalVelocity;
    return v != null ? v.toStringAsFixed(1) : _noData;
  }

  static String? _updateRssi(TileSnapshot c) {
    final m = c.telemetry;
    return m != null ? '${m.rssi} dBm' : _noData;
  }

  static String? _updatePacketAge(TileSnapshot c) {
    final age = c.lastPacketAge;
    return age != null ? age.toStringAsFixed(1) : _noData;
  }

  static bool? _packetAgeGood(TileSnapshot c) =>
      c.lastPacketAge == null || c.lastPacketAge! < 10
          ? true
          : false;

  static String? _updateRemoteOnline(TileSnapshot c) =>
      c.remoteOnline ? 'ONLINE' : 'OFFLINE';

  static bool? _onlineGood(TileSnapshot c) => c.remoteOnline;

  // status-bar recoveries

  static String? _updateConnection(TileSnapshot c) =>
      c.state.displayName;

  static bool? _connectionGood(TileSnapshot c) => c.isConnected;

  static String? _updateGsUid(TileSnapshot c) =>
      c.groundStationUid ?? _noData;

  static String? _updateRemoteUid(TileSnapshot c) =>
      c.selectedRemoteLabel ?? c.selectedRemoteUid ?? _noData;

  static String? _updateLocalFix(TileSnapshot c) {
    final fix = c.telemetry?.localFix;
    if (fix?.hasFix == true) return 'GPS FIX';
    if (fix != null) return 'NO FIX';
    return _noData;
  }

  static bool? _localFixGood(TileSnapshot c) =>
      c.telemetry?.localFix?.hasFix == true;

  static String? _updateLocalLatitude(TileSnapshot c) =>
      _formatLat(c.telemetry?.localFix?.latitude);

  static String? _updateLocalLongitude(TileSnapshot c) =>
      _formatLon(c.telemetry?.localFix?.longitude);

  static String? _updateLocalAltitude(TileSnapshot c) {
    final alt = c.telemetry?.localFix?.altitude;
    return alt != null ? alt.toStringAsFixed(1) : _noData;
  }

  // ------------------------------------------------------------- helpers

  static String? _formatLat(double? lat) {
    if (lat == null) return _noData;
    return '${lat.abs().toStringAsFixed(5)}° ${lat < 0 ? 'S' : 'N'}';
  }

  static String? _formatLon(double? lon) {
    if (lon == null) return _noData;
    return '${lon.abs().toStringAsFixed(5)}° ${lon < 0 ? 'W' : 'E'}';
  }
}
