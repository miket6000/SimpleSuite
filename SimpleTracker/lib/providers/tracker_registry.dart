import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/gps_fix.dart';
import '../models/tracker_record.dart';
import 'tracker_registry_store.dart';

/// The durable registry of every tracker (and the ground station) the app
/// has ever seen, keyed by uid.
///
/// This is the single tracker storage: it replaces the per-name file and
/// the single last-GNSS-lock file the app used before, and it is the
/// foundation for the tracker features still to come (several trackers on
/// the map at once, rapid switching between them, …).
///
/// A tracker that is lost — out of range, flat battery, or the ground
/// station unplugged — keeps its record: the map shows its last known
/// position from here instead of losing the location entirely.
///
/// Sightings arrive from the TrackerProvider's event renders: discovery
/// and channel-audit hits record [TrackerRecord.lastSeen] and the
/// channel, telemetry and the local-fix stream also record the position.
/// Persistence is debounced (telemetry lands ~1 Hz, so disk writes are
/// coalesced — a kill inside the window loses only the newest
/// timestamps).
class TrackerRegistry extends ChangeNotifier {
  TrackerRegistry({TrackerRegistryStore? store})
      : _store = store ?? TrackerRegistryStore() {
    unawaited(_load());
  }

  final TrackerRegistryStore _store;
  final Map<String, TrackerRecord> _records = {};
  bool _loaded = false;
  bool _disposed = false;
  Timer? _saveDebounce;
  // Saves are chained through one tail so a debounced save and a startup
  // save can never write concurrently (the file itself is written via
  // temp+rename, but overlapping writers would still race the rename).
  Future<void> _saveTail = Future<void>.value();

  static const _saveDebounceDelay = Duration(seconds: 5);

  /// True once the startup load has landed; the map waits for this so its
  /// fallback view does not get built from an empty registry and stay
  /// there (the same guard the old last-GNSS-lock load had).
  bool get loaded => _loaded;

  /// All records (uid order = insertion order).
  List<TrackerRecord> get records => List.unmodifiable(_records.values);

  TrackerRecord? recordFor(String? uid) =>
      (uid == null || uid.isEmpty) ? null : _records[uid];

  /// The user-assigned name for [uid], or null when it has none.
  String? nameFor(String? uid) => recordFor(uid)?.name;

  /// The user-assigned colour id (a [TrackerColors] palette id) for
  /// [uid], or null when it has none.
  String? colorFor(String? uid) => recordFor(uid)?.color;

  /// The preset channel for [uid], or null when unknown.
  int? channelFor(String? uid) => recordFor(uid)?.channel;

  /// The map's fallback view when nothing is live: the newest positioned
  /// record, preferring trackers over the ground station (the rocket is
  /// the thing being hunted). Null when nothing has ever been positioned.
  TrackerRecord? fallbackRecord() {
    TrackerRecord? best;
    for (final record in _records.values) {
      if (!record.hasPosition) continue;
      if (best == null || _fallbackComparesBetter(record, best)) {
        best = record;
      }
    }
    return best;
  }

  /// True when [a] beats [b] as the fallback view: a tracker outranks the
  /// ground station, then the newest sighting wins.
  static bool _fallbackComparesBetter(TrackerRecord a, TrackerRecord b) {
    if (a.isGroundStation != b.isGroundStation) return !a.isGroundStation;
    final aSeen = a.lastSeen?.millisecondsSinceEpoch ?? 0;
    final bSeen = b.lastSeen?.millisecondsSinceEpoch ?? 0;
    return aSeen > bSeen;
  }

  /// The ground station's record, found by its flag rather than the live
  /// HELLO uid — the uid is gone the moment the station disconnects (the
  /// exact moment its last-known marker must appear).
  TrackerRecord? groundStationRecord() {
    TrackerRecord? best;
    for (final record in _records.values) {
      if (!record.isGroundStation) continue;
      if (best == null ||
          (record.lastSeen?.millisecondsSinceEpoch ?? 0) >
              (best.lastSeen?.millisecondsSinceEpoch ?? 0)) {
        best = record;
      }
    }
    return best;
  }

  // ---------------------------------------------------------------------------
  // Sightings
  // ---------------------------------------------------------------------------

  /// A sighting with no position (a discovery row or a channel-audit
  /// hit): bumps lastSeen and records the channel when it is known. A
  /// null [channel] never clobbers a channel already on record.
  void observeSeen(String uid, {int? channel}) {
    if (uid.isEmpty) return;
    final record = _records.putIfAbsent(uid, () => TrackerRecord(uid: uid));
    record.lastSeen = DateTime.now();
    if (channel != null) record.channel = channel;
    _notifyAndScheduleSave();
  }

  /// A sighting that carries a fix (EVT_TELEMETRY, EVT_LOCAL_FIX):
  /// [observeSeen] plus — when the fix reports a real, mappable position
  /// — the last known location/altitude. A fix without a position (the
  /// connected-but-unlocked zeroed packet) is still a sighting; it must
  /// not overwrite the last known position with (0,0).
  void observeFix(String uid, GpsFix? fix, {bool isGroundStation = false}) {
    if (uid.isEmpty) return;
    final record = _records.putIfAbsent(uid, () => TrackerRecord(uid: uid));
    record.lastSeen = DateTime.now();
    if (isGroundStation) record.isGroundStation = true;
    if (fix?.hasValidPosition == true) {
      record.lastLatitude = fix!.latitude;
      record.lastLongitude = fix.longitude;
      record.lastAltitude = fix.altitude;
    }
    _notifyAndScheduleSave();
  }

  // ---------------------------------------------------------------------------
  // Names (app-local labels; the uid is never changed)
  // ---------------------------------------------------------------------------

  /// Name or rename a tracker. An empty [name] clears the label so the
  /// row/marker falls back to the uid again (the record and its other
  /// facts stay).
  void setName(String uid, String name) {
    if (uid.isEmpty) return;
    final trimmed = name.trim();
    final record = _records[uid];
    if (record == null) {
      // Naming a tracker that was never heard (possible right after the
      // legacy-name import, or a stray uid) — the name alone is a record.
      if (trimmed.isEmpty) return;
      _records[uid] = TrackerRecord(uid: uid, name: trimmed);
    } else {
      record.name = trimmed.isEmpty ? null : trimmed;
    }
    _notifyAndScheduleSave();
  }

  // ---------------------------------------------------------------------------
  // Colours (app-local; the uid is never changed)
  // ---------------------------------------------------------------------------

  /// Assign a colour to a tracker ([TrackerColors] palette id). Null or
  /// empty [colorId] clears the colour so the row/marker falls back to
  /// the default rendering (the record and its other facts stay).
  void setColor(String uid, String? colorId) {
    if (uid.isEmpty) return;
    final trimmed = colorId?.trim();
    final record = _records[uid];
    if (record == null) {
      // Colouring a tracker that was never heard — the colour alone is
      // a record (same rule as [setName]).
      if (trimmed == null || trimmed.isEmpty) return;
      _records[uid] = TrackerRecord(uid: uid, color: trimmed);
    } else {
      record.color = (trimmed == null || trimmed.isEmpty) ? null : trimmed;
    }
    _notifyAndScheduleSave();
  }

  // ---------------------------------------------------------------------------
  // Startup load / persistence
  // ---------------------------------------------------------------------------

  Future<void> _load() async {
    TrackerLoadResult result;
    try {
      result = await _store.load();
    } catch (_) {
      // Belt and braces: even a throwing store must not wedge the load
      // (and must not be persisted over).
      result = const TrackerLoadResult({}, readFailed: true);
    }
    if (_disposed) return;
    // Field-wise merge (not replace): a mutation that landed while the
    // load was in flight (a fast rename or an early sighting) keeps what
    // it already holds, and any field the file knows that memory does
    // not (the previous run's position, say) is adopted from the file.
    for (final entry in result.records.entries) {
      final existing = _records[entry.key];
      if (existing == null) {
        _records[entry.key] = entry.value;
      } else {
        _adoptMissingFields(existing, entry.value);
      }
    }
    _loaded = true;
    // Always notify: the map waits on [loaded] (empty first runs have no
    // records, but the fallback view still needs to render).
    notifyListeners();
    // A failed/corrupt read means the file's state is unknown — persist
    // nothing now; the in-memory state will land on the next real
    // mutation (or is safe because the corrupt file was renamed aside).
    if (!result.unsafeToPersist) {
      unawaited(_persistNow());
    }
  }

  /// Fill [record]'s unknown fields from the file's snapshot [from].
  static void _adoptMissingFields(TrackerRecord record, TrackerRecord from) {
    record.name ??= from.name;
    record.color ??= from.color;
    record.channel ??= from.channel;
    if (from.isGroundStation) record.isGroundStation = true;
    if (record.lastSeen == null ||
        (from.lastSeen != null && from.lastSeen!.isAfter(record.lastSeen!))) {
      record.lastSeen = from.lastSeen;
    }
    if (!record.hasPosition && from.hasPosition) {
      record.lastLatitude = from.lastLatitude;
      record.lastLongitude = from.lastLongitude;
      record.lastAltitude = from.lastAltitude;
    }
  }

  /// Immediate persist (used by the startup path — the legacy migration
  /// must land on disk exactly once — and by tests via [flush]).
  Future<void> _persistNow() {
    _saveDebounce?.cancel();
    _saveDebounce = null;
    final next = _saveTail.then((_) => _store.save(_records.values));
    _saveTail = next.catchError((_) {});
    return next;
  }

  /// Test seam: persist whatever is pending right now.
  @visibleForTesting
  Future<void> flush() => _persistNow();

  void _notifyAndScheduleSave() {
    if (_disposed) return;
    notifyListeners();
    _saveDebounce ??= Timer(_saveDebounceDelay, () {
      _saveDebounce = null;
      if (_disposed) return;
      unawaited(_persistNow());
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _saveDebounce?.cancel();
    _saveDebounce = null;
    super.dispose();
  }
}
