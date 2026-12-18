import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Persists user-assigned tracker display names, keyed by UID.
///
/// Names are an app-local label only — the UID (and the radio pairing) is
/// never changed. The mapping lives in the app-support directory using the
/// same properties-file convention as [ListenTargetStore] and
/// [TileLayoutStore]; I/O failures are swallowed (best-effort persistence).
class TrackerNameStore {
  static const _fileName = 'tracker-names.properties';
  static const _header = '# SimpleTracker tracker names';

  /// Injectable file location for tests (the real app uses the default).
  final Future<File> Function() fileFactory;

  TrackerNameStore({Future<File> Function()? fileFactory})
      : fileFactory = fileFactory ?? _defaultFile;

  static Future<File> _defaultFile() async {
    final dir = await getApplicationSupportDirectory();
    await Directory(dir.path).create(recursive: true);
    return File(p.join(dir.path, _fileName));
  }

  /// All (uid, name) pairs, or an empty map when absent/malformed.
  Future<Map<String, String>> load() async {
    try {
      final file = await fileFactory();
      if (!await file.exists()) return <String, String>{};
      return parse(await file.readAsString());
    } catch (_) {
      return <String, String>{};
    }
  }

  /// Replace the persisted mapping with [names].
  Future<void> save(Map<String, String> names) async {
    try {
      final file = await fileFactory();
      final parent = file.parent;
      if (!await parent.exists()) {
        await parent.create(recursive: true);
      }
      await file.writeAsString(serialize(names), flush: true);
    } catch (_) {
      // best-effort persistence
    }
  }

  /// Percent-encode both columns so names may contain spaces, '=' or
  /// newlines without corrupting the line-oriented file.
  static String serialize(Map<String, String> names) {
    final buffer = StringBuffer('$_header\n');
    for (final entry in names.entries) {
      if (entry.key.isEmpty || entry.value.isEmpty) continue;
      buffer.writeln('${Uri.encodeQueryComponent(entry.key)}='
          '${Uri.encodeQueryComponent(entry.value)}');
    }
    return buffer.toString();
  }

  /// Decode a serialized file, ignoring comments and malformed lines.
  static Map<String, String> parse(String contents) {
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
        // Skip a malformed line; keep the rest of the file usable.
      }
    }
    return names;
  }
}
