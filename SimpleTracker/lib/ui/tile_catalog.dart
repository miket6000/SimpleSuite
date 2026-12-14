import '../models/gps_fix.dart';
import '../models/telemetry_model.dart';

/// Immutable snapshot of everything the tile updaters read from the
/// provider (Java `TileContext` parity).
final class TileSnapshot {
  final bool connected;
  final TelemetryModel? telemetry;
  final GpsFix? remoteFix;
  final double? lastPacketAge;
  final bool remoteOnline;

  const TileSnapshot({
    required this.connected,
    required this.telemetry,
    required this.remoteFix,
    required this.lastPacketAge,
    required this.remoteOnline,
  });

  /// Java TileContext.hasRemoteFix(): connected && fix located && the fix
  /// reports a positive fix quality.
  bool get hasRemoteFix =>
      connected &&
      remoteFix != null &&
      remoteFix!.hasFix == true &&
      remoteFix!.latitude != null &&
      remoteFix!.longitude != null;
}

/// Catalog entry for a placeable tile: key, title, unit and the value/good
/// renderers reading a [TileSnapshot]. The list order defines the default
/// layout order. Port of Java `TileType` (record + BiConsumer updaters).
final class TileCatalog {
  final String key;
  final String title;
  final String? unit;
  final String? Function(TileSnapshot ctx) value;
  final bool? Function(TileSnapshot ctx)? good;

  const TileCatalog(this.key, this.title, this.unit, this.value, [this.good]);

  static const _noData = '—';

  static const all = <TileCatalog>[
    TileCatalog('fix', 'Fix', null, _updateFix, _fixGood),
    TileCatalog('satellites', 'Satellites', null, _updateSatellites),
    TileCatalog('latitude', 'Latitude', '°', _updateLatitude),
    TileCatalog('longitude', 'Longitude', '°', _updateLongitude),
    TileCatalog('altitude', 'Altitude', 'm', _updateAltitude),
    TileCatalog('distance', 'Distance', 'm', _updateDistance),
    TileCatalog('bearing', 'Bearing', '°', _updateBearing),
    TileCatalog('elevation', 'Elevation', '°', _updateElevation),
    TileCatalog(
        'vertical_velocity', 'Vertical Velocity', 'm/s',
        _updateVerticalVelocity),
    TileCatalog('rssi', 'RSSI', 'dBm', _updateRssi),
    TileCatalog('packet_age', 'Packet Age', 's', _updatePacketAge,
        _packetAgeGood),
    TileCatalog('remote_online', 'Remote Online', null, _updateRemoteOnline,
        _onlineGood),
  ];

  static final Map<String, TileCatalog> _byKey = {
    for (final t in all) t.key: t,
  };

  /// Keys in default-layout order (used to build the default layout).
  static List<String> keysInDefaultOrder() =>
      all.map((t) => t.key).toList();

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
