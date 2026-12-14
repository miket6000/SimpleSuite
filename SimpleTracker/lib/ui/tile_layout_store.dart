import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'tile_layout.dart';

/// Loads/saves the Overview tile layout as a small properties-style file
/// (format identical to the Java reference):
///
/// ```
/// # SimpleTracker overview tile layout
/// columns=3
/// tile=fix,0,0,1,1
/// ```
///
/// Unknown keys, malformed lines and overlaps are resolved by
/// [TileLayout.sanitize] on load; a missing or unreadable file falls back
/// to the default layout; a well-formed file with no tile lines is a
/// legitimate empty layout and is honored.
///
/// Port of Java `TileLayoutStore`. The file lives in the app-support
/// directory (XDG config on Linux) — deliberately NOT Java's
/// `~/.simpletracker/` path; parity scope is the format semantics.
final class TileLayoutStore {
  final Future<File> Function() fileFactory;

  TileLayoutStore({Future<File> Function()? fileFactory})
      : fileFactory = fileFactory ?? _defaultFile;

  static Future<File> _defaultFile() async {
    final dir = await getApplicationSupportDirectory();
    await Directory(dir.path).create(recursive: true);
    return File(p.join(dir.path, 'overview-layout.properties'));
  }

  /// Load and sanitize the stored layout, or the default layout on any
  /// failure.
  Future<TileLayout> loadOrDefault() async {
    try {
      final file = await fileFactory();
      if (await file.exists()) {
        final parsed = parse(await file.readAsLines());
        if (parsed != null) {
          return parsed;
        }
        // tile layout unusable, using default
      }
    } catch (_) {
      // tile layout load failed — fall through to default
    }
    return TileLayout.defaultLayout();
  }

  /// Persist the layout; failures are swallowed (best-effort).
  Future<void> save(TileLayout layout) async {
    try {
      final file = await fileFactory();
      final parent = file.parent;
      if (!await parent.exists()) {
        await parent.create(recursive: true);
      }
      await file.writeAsString(serialize(layout), flush: true);
    } catch (_) {
      // best-effort, mirrors Java's UiErrorLog-and-swallow
    }
  }

  // ------------------------------------------------------------- codec

  static String serialize(TileLayout layout) {
    final sb = StringBuffer()
      ..writeln('# SimpleTracker overview tile layout')
      ..writeln('columns=${layout.columns}');
    for (final tp in layout.placements) {
      sb.writeln('tile=${tp.key},${tp.col},${tp.row},'
          '${tp.colSpan},${tp.rowSpan}');
    }
    return sb.toString();
  }

  /// Parse the file contents; returns null when anything is malformed (the
  /// caller then falls back to the default layout).
  static TileLayout? parse(List<String> lines) {
    int? columns;
    final raw = <TilePlacement>[];
    for (var line in lines) {
      final trimmed = line.trim();
      if (trimmed.isEmpty || trimmed.startsWith('#')) {
        continue;
      }
      if (trimmed.startsWith('columns=')) {
        final value = int.tryParse(trimmed.substring(8).trim());
        if (value == null) return null;
        columns = value;
      } else if (trimmed.startsWith('tile=')) {
        final parts = trimmed.substring(5).split(',');
        if (parts.length != 5) return null;
        final col = int.tryParse(parts[1].trim());
        final row = int.tryParse(parts[2].trim());
        final colSpan = int.tryParse(parts[3].trim());
        final rowSpan = int.tryParse(parts[4].trim());
        if (col == null || row == null || colSpan == null || rowSpan == null) {
          return null;
        }
        raw.add(TilePlacement(parts[0].trim(), col, row, colSpan, rowSpan));
      }
      // Unknown prefixes are ignored (forward compatibility).
    }
    return TileLayout.sanitize(columns ?? 3, raw);
  }
}
