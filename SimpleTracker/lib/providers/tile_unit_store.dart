import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Persists the user's per-tile unit choice for the Overview grid
/// (tile key → unit id, e.g. altitude → 'ft'), selected via the tile's
/// long-press menu and remembered across sessions.
///
/// Both columns are simple identifiers (no spaces or '='), so the
/// properties file needs no encoding — unlike [TrackerNameStore]'s
/// free-text values. Lives in the app-support directory using the same
/// properties-file convention as [TrackerNameStore] and
/// [TileLayoutStore]; I/O failures are swallowed (best-effort
/// persistence).
class TileUnitStore {
  static const _fileName = 'tile-units.properties';
  static const _header = '# SimpleTracker overview tile units';

  /// Injectable file location for tests (the real app uses the default).
  final Future<File> Function() fileFactory;

  TileUnitStore({Future<File> Function()? fileFactory})
      : fileFactory = fileFactory ?? _defaultFile;

  static Future<File> _defaultFile() async {
    final dir = await getApplicationSupportDirectory();
    await Directory(dir.path).create(recursive: true);
    return File(p.join(dir.path, _fileName));
  }

  /// All (tileKey, unitId) pairs, or an empty map when absent/malformed.
  Future<Map<String, String>> load() async {
    try {
      final file = await fileFactory();
      if (!await file.exists()) return <String, String>{};
      return parse(await file.readAsString());
    } catch (_) {
      return <String, String>{};
    }
  }

  /// Replace the persisted mapping with [units].
  Future<void> save(Map<String, String> units) async {
    try {
      final file = await fileFactory();
      final parent = file.parent;
      if (!await parent.exists()) {
        await parent.create(recursive: true);
      }
      await file.writeAsString(serialize(units), flush: true);
    } catch (_) {
      // best-effort persistence
    }
  }

  static String serialize(Map<String, String> units) {
    final buffer = StringBuffer('$_header\n');
    for (final entry in units.entries) {
      if (entry.key.isEmpty || entry.value.isEmpty) continue;
      buffer.writeln('${entry.key}=${entry.value}');
    }
    return buffer.toString();
  }

  /// Decode a serialized file, ignoring comments and malformed lines.
  /// Unknown tile keys / unit ids are harmless: [TileCatalog.unitById]
  /// falls back to the catalog default at render time.
  static Map<String, String> parse(String contents) {
    final units = <String, String>{};
    for (final rawLine in contents.split('\n')) {
      final line = rawLine.trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      final separator = line.indexOf('=');
      if (separator <= 0) continue;
      final key = line.substring(0, separator).trim();
      final value = line.substring(separator + 1).trim();
      if (key.isNotEmpty && value.isNotEmpty) units[key] = value;
    }
    return units;
  }
}
