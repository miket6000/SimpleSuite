import '../logic/geo_tools.dart';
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

/// A user-selectable unit for a tile: a stable [id] persisted in the
/// unit store, a human-readable [label] for the chooser menu, the
/// [symbol] rendered inline next to the value, and [format] rendering
/// the snapshot as the value string (the dash when there is no data).
final class TileUnitOption {
  final String id;
  final String label;
  final String symbol;
  final String? Function(TileSnapshot ctx) format;

  const TileUnitOption(this.id, this.label, this.symbol, this.format);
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

  /// Per-snapshot unit override for tiles whose unit depends on the value
  /// (e.g. a latitude's ° N / ° S hemisphere). When non-null it wins over
  /// the static [unit]; the card hides the unit anyway while there is no
  /// value, so returning null here just suppresses it.
  final String? Function(TileSnapshot ctx)? unitOf;

  /// Unit alternatives the user can pick from the tile's long-press menu
  /// (null/empty = no choice). [value] and [unit] are the DEFAULT
  /// rendering; [valueFor]/[unitFor] resolve the user's stored choice.
  final List<TileUnitOption> units;

  final bool defaultTile;
  final String? Function(TileSnapshot ctx) value;
  final bool? Function(TileSnapshot ctx)? good;

  const TileCatalog(this.key, this.title, this.unit,
      {this.unitOf,
      this.units = const [],
      this.defaultTile = true,
      required this.value,
      this.good});

  /// The unit to render next to the value for [ctx]: the user's chosen
  /// unit's symbol, the per-snapshot override when one is defined, else
  /// the static [unit].
  String? unitFor(TileSnapshot ctx, String? unitId) =>
      unitById(unitId)?.symbol ?? (unitOf?.call(ctx) ?? unit);

  /// The value string for [ctx] in the user's chosen unit; an unknown or
  /// stale stored id falls back to the default rendering.
  String? valueFor(TileSnapshot ctx, String? unitId) {
    final u = unitById(unitId);
    return u != null ? u.format(ctx) : value(ctx);
  }

  /// The unit option with the given stored id, or null (no alternative
  /// requested, or the stored id no longer exists in the catalog).
  TileUnitOption? unitById(String? id) {
    if (id == null) return null;
    for (final u in units) {
      if (u.id == id) return u;
    }
    return null;
  }

  static const _noData = '—';

  /// True when [value] is null or the no-data dash — the card renders the
  /// dash alone (no inline unit) in that case.
  static bool isNoData(String? value) => value == null || value == _noData;

  static const all = <TileCatalog>[
    // --- the 12 Java-parity tiles (default layout) ---
    TileCatalog('fix', 'Fix', null, value: _updateFix, good: _fixGood),
    TileCatalog('satellites', 'Satellites', null, value: _updateSatellites),
    TileCatalog('latitude', 'Latitude', '°',
        unitOf: _latUnit, value: _updateLatitude),
    TileCatalog('longitude', 'Longitude', '°',
        unitOf: _lonUnit, value: _updateLongitude),
    TileCatalog('altitude', 'Altitude', 'm', value: _updateAltitude, units: [
      TileUnitOption('m', 'Metres', 'm', _updateAltitude),
      TileUnitOption('ft', 'Feet', 'ft', _altFt),
    ]),
    TileCatalog('distance', 'Distance', 'm', value: _updateDistance, units: [
      TileUnitOption('m', 'Metres', 'm', _updateDistance),
      TileUnitOption('ft', 'Feet', 'ft', _distFt),
      TileUnitOption('km', 'Kilometres', 'km', _distKm),
      TileUnitOption('mi', 'Miles', 'mi', _distMi),
    ]),
    TileCatalog('bearing', 'Bearing', '°', value: _updateBearing),
    TileCatalog('elevation', 'Elevation', '°', value: _updateElevation),
    TileCatalog('vertical_velocity', 'Vertical Velocity', 'm/s',
        value: _updateVerticalVelocity,
        units: [
          TileUnitOption(
              'm/s', 'Metres/second', 'm/s', _updateVerticalVelocity),
          TileUnitOption('ft/s', 'Feet/second', 'ft/s', _vvFtS),
        ]),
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
        defaultTile: false, unitOf: _localLatUnit, value: _updateLocalLatitude),
    TileCatalog('local_longitude', 'Local Longitude', '°',
        defaultTile: false,
        unitOf: _localLonUnit,
        value: _updateLocalLongitude),
    TileCatalog('local_altitude', 'Local Altitude', 'm',
        defaultTile: false,
        value: _updateLocalAltitude,
        units: [
          TileUnitOption('m', 'Metres', 'm', _updateLocalAltitude),
          TileUnitOption('ft', 'Feet', 'ft', _localAltFt),
        ]),
    TileCatalog('altitude_agl', 'Altitude (AGL)', 'm',
        defaultTile: false,
        value: _updateAltitudeAgl,
        units: [
          TileUnitOption('m', 'Metres', 'm', _updateAltitudeAgl),
          TileUnitOption('ft', 'Feet', 'ft', _aglFt),
        ]),
    TileCatalog('compass_bearing', 'Compass Bearing', null,
        defaultTile: false, value: _updateCompassBearing),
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

  static String? _updateLatitude(TileSnapshot c) =>
      _formatCoord(c.remoteFix?.latitude);

  static String? _updateLongitude(TileSnapshot c) =>
      _formatCoord(c.remoteFix?.longitude);

  static String? _latUnit(TileSnapshot c) =>
      _hemiUnit(c.remoteFix?.latitude, 'S', 'N');

  static String? _lonUnit(TileSnapshot c) =>
      _hemiUnit(c.remoteFix?.longitude, 'W', 'E');

  static String? _updateAltitude(TileSnapshot c) {
    final alt = c.remoteFix?.altitude;
    return alt != null ? alt.toStringAsFixed(1) : _noData;
  }

  static String? _updateDistance(TileSnapshot c) {
    final d = c.telemetry?.distance;
    return d != null ? d.toStringAsFixed(0) : _noData;
  }

  // the value never carries its own unit any more: the card renders
  // spec.unitFor(snapshot) inline beside it, so duplicating ° / dBm in the
  // value string would show the unit twice (also on Java's tiles).
  static String? _updateBearing(TileSnapshot c) {
    final b = c.telemetry?.bearing;
    return b != null ? b.toStringAsFixed(0) : _noData;
  }

  static String? _updateElevation(TileSnapshot c) {
    final e = c.telemetry?.elevation;
    return e != null ? e.toStringAsFixed(1) : _noData;
  }

  static String? _updateVerticalVelocity(TileSnapshot c) {
    final v = c.telemetry?.verticalVelocity;
    return v != null ? v.toStringAsFixed(1) : _noData;
  }

  static String? _updateRssi(TileSnapshot c) {
    final m = c.telemetry;
    return m != null ? '${m.rssi}' : _noData;
  }

  static String? _updatePacketAge(TileSnapshot c) {
    final age = c.lastPacketAge;
    return age != null ? age.toStringAsFixed(1) : _noData;
  }

  static bool? _packetAgeGood(TileSnapshot c) =>
      c.lastPacketAge == null || c.lastPacketAge! < 10 ? true : false;

  static String? _updateRemoteOnline(TileSnapshot c) =>
      c.remoteOnline ? 'ONLINE' : 'OFFLINE';

  static bool? _onlineGood(TileSnapshot c) => c.remoteOnline;

  // status-bar recoveries

  static String? _updateConnection(TileSnapshot c) => c.state.displayName;

  static bool? _connectionGood(TileSnapshot c) => c.isConnected;

  static String? _updateGsUid(TileSnapshot c) => c.groundStationUid ?? _noData;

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
      _formatCoord(c.telemetry?.localFix?.latitude);

  static String? _updateLocalLongitude(TileSnapshot c) =>
      _formatCoord(c.telemetry?.localFix?.longitude);

  static String? _localLatUnit(TileSnapshot c) =>
      _hemiUnit(c.telemetry?.localFix?.latitude, 'S', 'N');

  static String? _localLonUnit(TileSnapshot c) =>
      _hemiUnit(c.telemetry?.localFix?.longitude, 'W', 'E');

  static String? _updateLocalAltitude(TileSnapshot c) {
    final alt = c.telemetry?.localFix?.altitude;
    return alt != null ? alt.toStringAsFixed(1) : _noData;
  }

  static String? _updateAltitudeAgl(TileSnapshot c) {
    final agl = c.telemetry?.altitudeAgl;
    return agl != null ? agl.toStringAsFixed(1) : _noData;
  }

  /// The 16-point compass label of the ground-station→tracker bearing
  /// (N, NNE, NE, …); the numeric bearing stays on the Bearing tile.
  static String? _updateCompassBearing(TileSnapshot c) {
    final compass = bearingToCompass(c.telemetry?.bearing);
    return compass ?? _noData;
  }

  // Unit alternatives: raw SI value → display string in the option's
  // unit (the dash when there is no data, so the card hides the unit).
  static String? _convert(double? v, double factor, int digits) {
    if (v == null) return _noData;
    return (v * factor).toStringAsFixed(digits);
  }

  static String? _altFt(TileSnapshot c) =>
      _convert(c.remoteFix?.altitude, 3.28084, 0);

  static String? _distFt(TileSnapshot c) =>
      _convert(c.telemetry?.distance, 3.28084, 0);

  static String? _distKm(TileSnapshot c) =>
      _convert(c.telemetry?.distance, 0.001, 2);

  static String? _distMi(TileSnapshot c) =>
      _convert(c.telemetry?.distance, 1 / 1609.344, 2);

  static String? _vvFtS(TileSnapshot c) =>
      _convert(c.telemetry?.verticalVelocity, 3.28084, 1);

  static String? _localAltFt(TileSnapshot c) =>
      _convert(c.telemetry?.localFix?.altitude, 3.28084, 0);

  static String? _aglFt(TileSnapshot c) =>
      _convert(c.telemetry?.altitudeAgl, 3.28084, 0);

  // ------------------------------------------------------------- helpers

  /// Signed coordinate as an unsigned 5-decimal value; the hemisphere
  /// (° N/S/W/E) is carried by the tile's dynamic unit instead.
  static String? _formatCoord(double? degrees) {
    if (degrees == null) return _noData;
    return degrees.abs().toStringAsFixed(5);
  }

  /// '° H' for the hemisphere of [degrees], or null when there is no fix
  /// (the card hides the unit with the value anyway).
  static String? _hemiUnit(double? degrees, String negative, String positive) {
    if (degrees == null) return null;
    return '° ${degrees < 0 ? negative : positive}';
  }
}
