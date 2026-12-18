import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../models/gps_fix.dart';

/// The NZ Rocketry Association launch field (Kneebone Rd, Orini — the
/// Taupiri site): the map's fallback view when no GNSS lock has ever been
/// recorded.
const ({double latitude, double longitude}) nzraLaunchField = (
  latitude: -37.5553827,
  longitude: 175.2427935,
);

/// Picks the position of the last valid GNSS lock from the live fixes:
/// the remote tracker's lock wins, the ground station's is the fallback.
/// Returns null when neither reports a positioned lock.
({double latitude, double longitude})? lockPositionFrom(
    GpsFix? remoteFix, GpsFix? localFix) {
  ({double latitude, double longitude})? of(GpsFix? fix) {
    if (fix?.hasFix != true) return null;
    final lat = fix!.latitude;
    final lon = fix.longitude;
    // A lock bit without real coordinates is the connected-but-unlocked
    // case: never record (0,0) as the last GNSS lock.
    if (!isValidMapPosition(lat, lon)) return null;
    return (latitude: lat!, longitude: lon!);
  }

  return of(remoteFix) ?? of(localFix);
}

/// Persists the last position where a GNSS lock was seen, so the map can
/// fall back to a meaningful view when no live fix exists — even across
/// app restarts. Properties-style file in the app-support directory,
/// same pattern as [TileLayoutStore] (lib/ui/tile_layout_store.dart):
///
/// ```
/// # SimpleTracker last GNSS lock
/// lat=-37.555400
/// lon=175.242800
/// ```
///
/// Malformed files are treated as "no record"; saves are best-effort.
final class LastGnssLockStore {
  final Future<File> Function() fileFactory;

  LastGnssLockStore({Future<File> Function()? fileFactory})
      : fileFactory = fileFactory ?? _defaultFile;

  static Future<File> _defaultFile() async {
    final dir = await getApplicationSupportDirectory();
    await Directory(dir.path).create(recursive: true);
    return File(p.join(dir.path, 'last-gnss-lock.properties'));
  }

  /// Load the recorded lock position, or null when there is no record (or
  /// the file is malformed).
  Future<({double latitude, double longitude})?> load() async {
    try {
      final file = await fileFactory();
      if (await file.exists()) {
        return parse(await file.readAsLines());
      }
    } catch (_) {
      // load failed — treat as no record
    }
    return null;
  }

  /// Persist the lock position; failures are swallowed (best-effort).
  Future<void> save(double latitude, double longitude) async {
    try {
      final file = await fileFactory();
      final parent = file.parent;
      if (!await parent.exists()) {
        await parent.create(recursive: true);
      }
      await file.writeAsString(serialize(latitude, longitude), flush: true);
    } catch (_) {
      // best-effort, mirrors TileLayoutStore's swallow
    }
  }

  // ------------------------------------------------------------- codec

  static String serialize(double latitude, double longitude) {
    return '# SimpleTracker last GNSS lock\n'
        'lat=$latitude\n'
        'lon=$longitude\n';
  }

  /// Parse the file contents; returns null when anything is malformed.
  static ({double latitude, double longitude})? parse(List<String> lines) {
    double? lat;
    double? lon;
    for (final line in lines) {
      final trimmed = line.trim();
      if (trimmed.isEmpty || trimmed.startsWith('#')) continue;
      if (trimmed.startsWith('lat=')) {
        lat = double.tryParse(trimmed.substring(4).trim());
      } else if (trimmed.startsWith('lon=')) {
        lon = double.tryParse(trimmed.substring(4).trim());
      }
      // Unknown prefixes are ignored (forward compatibility).
    }
    if (lat == null || lon == null) return null;
    return (latitude: lat, longitude: lon);
  }
}
