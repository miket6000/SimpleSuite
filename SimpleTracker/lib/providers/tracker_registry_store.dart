import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/tracker_record.dart';

/// The outcome of a store load. [records] carries what could be read;
/// the flags tell the registry when it must NOT persist at startup (see
/// the class comment on [TrackerRegistryStore]).
class TrackerLoadResult {
  final Map<String, TrackerRecord> records;

  /// I/O failure while reading the registry file: its state is unknown.
  final bool readFailed;

  /// The file exists but does not parse (already renamed aside to
  /// `<name>.bad`).
  final bool corrupt;

  /// The legacy-name import was aborted because its source file could
  /// not be read (no registry file was created; retry next launch).
  final bool migrationAborted;

  const TrackerLoadResult(
    this.records, {
    this.readFailed = false,
    this.corrupt = false,
    this.migrationAborted = false,
  });

  /// True when a startup save would risk destroying data.
  bool get unsafeToPersist => readFailed || corrupt || migrationAborted;
}

/// Persists the tracker registry as a single JSON document in the
/// app-support directory:
///
/// ```
/// {"version":1,"trackers":[{"uid":"ecceb7e8","name":"Rocket A",
///   "channel":7,"lastSeen":"2026-12-19T…","lat":-37.5,"lon":175.2,"alt":42}]}
/// ```
///
/// This file replaces the tracker storage the app used before —
/// `tracker-names.properties` (names now live inside the records) and
/// `last-gnss-lock.properties` (the map's fallback view is now derived
/// from the per-tracker positions). The names mapping is migrated into
/// the registry the first time the file is created; the old lock file
/// held a single position with no uid, and the per-tracker records
/// supersede it from the first live fix onward.
///
/// Failure handling is deliberately asymmetric: a malformed or unreadable
/// file is never silently overwritten with an empty registry — the
/// unreadable file is renamed aside and the registry does not persist at
/// startup, so the next successful write starts from the in-memory state
/// without having destroyed the previous one. Saves write a temp file and
/// rename it into place (atomic on POSIX), so a kill mid-write cannot
/// leave a truncated registry behind.
class TrackerRegistryStore {
  static const _fileName = 'tracker-registry.json';
  static const _version = 1;
  static const _legacyNamesFile = 'tracker-names.properties';

  /// Injectable file location for tests (the real app uses the default).
  final Future<File> Function() fileFactory;

  TrackerRegistryStore({Future<File> Function()? fileFactory})
      : fileFactory = fileFactory ?? _defaultFile;

  static Future<File> _defaultFile() async {
    final dir = await getApplicationSupportDirectory();
    await Directory(dir.path).create(recursive: true);
    return File(p.join(dir.path, _fileName));
  }

  /// Load all records. [readFailed] marks an I/O failure (the file's
  /// state is unknown — the caller must not persist over it); [corrupt]
  /// marks a file that exists but does not parse (it is renamed aside
  /// here so the next save starts clean). An absent file triggers the
  /// one-time legacy-name import; [migrationAborted] marks an import
  /// whose legacy file could not be read (the registry file is not
  /// created, so the import is retried next launch).
  Future<TrackerLoadResult> load() async {
    try {
      final file = await fileFactory();
      if (!await file.exists()) {
        return await _migrateLegacyNames(file);
      }
      final contents = await file.readAsString();
      try {
        return TrackerLoadResult(parse(contents));
      } on FormatException {
        // Exists but unparseable: move it aside rather than let a
        // startup save overwrite the evidence with an empty registry.
        await _quarantine(file);
        return TrackerLoadResult(const {}, corrupt: true);
      }
    } catch (_) {
      // Read failed — the file's contents are unknown; never persist.
      return const TrackerLoadResult({}, readFailed: true);
    }
  }

  Future<void> _quarantine(File file) async {
    try {
      await file.rename(p.join(file.parent.path, '$_fileName.bad'));
    } catch (_) {
      // Quarantine is best-effort: not persisting at startup is the
      // actual protection.
    }
  }

  /// First run after the registry replaced the old stores: import the
  /// legacy `tracker-names.properties` (uid → name) as name-only records
  /// and persist the result so the migration happens exactly once. The
  /// legacy file itself is left in place — harmless, and deleting user
  /// data is not this code's call. When the legacy file cannot be read,
  /// no registry file is created (the import is retried next launch).
  Future<TrackerLoadResult> _migrateLegacyNames(File registryFile) async {
    final names = <String, String>{};
    try {
      final legacy = File(p.join(registryFile.parent.path, _legacyNamesFile));
      if (await legacy.exists()) {
        names.addAll(_parseLegacyNames(await legacy.readAsString()));
      }
    } catch (_) {
      return const TrackerLoadResult({}, migrationAborted: true);
    }
    if (names.isEmpty) return const TrackerLoadResult({});
    final records = <String, TrackerRecord>{
      for (final entry in names.entries)
        entry.key: TrackerRecord(uid: entry.key, name: entry.value),
    };
    // Persist immediately: without this, a launch that never mutates the
    // registry would re-run the import every start (and a rename that
    // lands before the next import could be clobbered by the stale file).
    await save(records.values);
    return TrackerLoadResult(records);
  }

  /// Decode a serialized document. Throws [FormatException] when the
  /// document is not a registry document at all (the caller quarantines
  /// the file); malformed entries inside a valid document are skipped so
  /// one bad record cannot lose the rest.
  static Map<String, TrackerRecord> parse(String contents) {
    final decoded = jsonDecode(contents);
    if (decoded is! Map || decoded['trackers'] is! List) {
      throw const FormatException('not a tracker registry document');
    }
    final records = <String, TrackerRecord>{};
    for (final entry in decoded['trackers'] as List) {
      final record = TrackerRecord.tryFromJson(entry);
      if (record != null) records[record.uid] = record;
    }
    return records;
  }

  static String serialize(Iterable<TrackerRecord> records) {
    return const JsonEncoder.withIndent('  ').convert({
      'version': _version,
      'trackers': [for (final record in records) record.toJson()],
    });
  }

  /// Persist the records atomically (temp file + rename) so a kill
  /// mid-write cannot leave a truncated registry; failures are swallowed
  /// (best-effort, mirroring the stores this replaces).
  Future<void> save(Iterable<TrackerRecord> records) async {
    try {
      final file = await fileFactory();
      final parent = file.parent;
      if (!await parent.exists()) {
        await parent.create(recursive: true);
      }
      final tmp = File(p.join(parent.path, '$_fileName.tmp'));
      await tmp.writeAsString(serialize(records), flush: true);
      await tmp.rename(file.path);
    } catch (_) {
      // best-effort persistence
    }
  }

  // ------------------------------------------------------- legacy codec

  /// The retired `tracker-names.properties` format: percent-encoded
  /// `uid=name` lines with `#` comments (see the removed
  /// TrackerNameStore). Malformed lines are skipped.
  static Map<String, String> _parseLegacyNames(String contents) {
    final names = <String, String>{};
    for (final rawLine in contents.split('\n')) {
      final line = rawLine.trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      final separator = line.indexOf('=');
      if (separator <= 0) continue;
      try {
        final uid = Uri.decodeQueryComponent(line.substring(0, separator));
        final name = Uri.decodeQueryComponent(line.substring(separator + 1));
        if (uid.isNotEmpty && name.isNotEmpty) names[uid] = name;
      } catch (_) {
        // Skip a malformed line; keep the rest usable.
      }
    }
    return names;
  }
}
