import 'gps_fix.dart';
import 'tracker_colors.dart';

/// One entry in the app's durable tracker registry
/// ([TrackerRegistry]): everything known about a tracker — or the
/// ground station — that survives out-of-range periods, flat batteries,
/// unplug events and app restarts.
///
/// A record is keyed by [uid] and accumulates:
/// - [channel]: the §9.1 preset channel the tracker was last heard on
///   (null when unknown — e.g. a tracker seen in a discovery window only);
/// - [name]: the user-assigned label (never transmitted; the uid and the
///   radio pairing are untouched);
/// - [color]: the user-assigned colour (a [TrackerColors] palette id,
///   never transmitted);
/// - [lastSeen]: when the tracker was last heard (any sighting);
/// - [lastLatitude]/[lastLongitude]/[lastAltitude]: the last fix that
///   carried a real, mappable position ([GpsFix.hasValidPosition]).
class TrackerRecord {
  TrackerRecord({
    required this.uid,
    this.name,
    this.color,
    this.channel,
    this.isGroundStation = false,
    this.lastSeen,
    this.lastLatitude,
    this.lastLongitude,
    this.lastAltitude,
  });

  /// Radio network id; the record key. Never empty.
  final String uid;

  /// User-assigned display name, or null to fall back to the uid.
  String? name;

  /// User-assigned colour (a [TrackerColors] palette id), or null when
  /// unassigned — rendering then falls back to the defaults (red live
  /// pin, grey lost pins).
  String? color;

  /// Preset channel number (CHn), or null when unknown.
  int? channel;

  /// True for the ground station's own record (uid from the §5.2 HELLO,
  /// position from the EVT_LOCAL_FIX stream).
  bool isGroundStation;

  /// When the tracker was last heard, or null when never seen live (a
  /// record can exist from a name import before the first sighting).
  DateTime? lastSeen;

  double? lastLatitude;
  double? lastLongitude;
  double? lastAltitude;

  /// True when [lastLatitude]/[lastLongitude] describe a real, mappable
  /// position (the connected-but-unlocked zeroed fix is not a position).
  bool get hasPosition => isValidMapPosition(lastLatitude, lastLongitude);

  /// 'CH7', or 'CH—' when the channel is unknown (same convention as the
  /// discovery rows — the label is never invented).
  String get channelLabel => channel == null ? 'CH—' : 'CH$channel';

  Map<String, Object?> toJson() => {
        'uid': uid,
        if (name != null) 'name': name,
        if (color != null) 'color': color,
        if (channel != null) 'channel': channel,
        if (isGroundStation) 'gs': true,
        if (lastSeen != null) 'lastSeen': lastSeen!.toUtc().toIso8601String(),
        if (lastLatitude != null) 'lat': lastLatitude,
        if (lastLongitude != null) 'lon': lastLongitude,
        if (lastAltitude != null) 'alt': lastAltitude,
      };

  /// Decodes a JSON map, or null when it does not describe a usable
  /// record (no uid, malformed numbers/timestamp). One bad entry must not
  /// lose the rest of the file, so callers skip nulls.
  static TrackerRecord? tryFromJson(Object? json) {
    if (json is! Map) return null;
    final uid = json['uid'];
    if (uid is! String || uid.isEmpty) return null;
    final record = TrackerRecord(uid: uid);
    if (json['name'] is String && (json['name'] as String).isNotEmpty) {
      record.name = json['name'] as String;
    }
    if (json['color'] is String && (json['color'] as String).isNotEmpty) {
      record.color = json['color'] as String;
    }
    if (json['channel'] is int) record.channel = json['channel'] as int;
    if (json['gs'] == true) record.isGroundStation = true;
    if (json['lastSeen'] is String) {
      record.lastSeen = DateTime.tryParse(json['lastSeen'] as String);
    }
    final lat = _asDouble(json['lat']);
    final lon = _asDouble(json['lon']);
    if (lat != null) record.lastLatitude = lat;
    if (lon != null) record.lastLongitude = lon;
    record.lastAltitude = _asDouble(json['alt']);
    return record;
  }

  static double? _asDouble(Object? value) =>
      value is num ? value.toDouble() : null;

  @override
  String toString() => 'TrackerRecord($uid, name=$name, color=$color, '
      '$channelLabel, lastSeen=$lastSeen, pos='
      '${hasPosition ? "$lastLatitude,$lastLongitude" : "none"})';
}
