import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// CR-4: persists the listening target (tracker uid + channel number)
/// across app restarts.
///
/// WHY (bench-verified focus-loss defect): Android (One UI) kills the app
/// in the background; on the next cold start the provider is fresh — no
/// discovered rows, no channel knowledge — while the TRACKER is still
/// paired and transmitting on its channel. Without a persisted target the
/// app shows "no tracker" forever (a paired tracker never answers
/// discovery, so even Start Scan cannot find it until the tracker is
/// power-cycled). With the target persisted, connect() re-attaches
/// invisibly: tune to the channel + SUBSCRIBE flags=0.
///
/// File lives in the app-support directory (same convention as
/// TileLayoutStore). Failures are swallowed — best-effort persistence.
class ListenTargetStore {
  final Future<File> Function() fileFactory;

  ListenTargetStore({Future<File> Function()? fileFactory})
      : fileFactory = fileFactory ?? _defaultFile;

  static Future<File> _defaultFile() async {
    final dir = await getApplicationSupportDirectory();
    await Directory(dir.path).create(recursive: true);
    return File(p.join(dir.path, 'listen-target.properties'));
  }

  /// Persist the listening target. [channel] may be null (channel not
  /// known yet — a pair-path listen); the restore then falls back to the
  /// pair flow.
  Future<void> save(String uid, int? channel) async {
    try {
      final file = await fileFactory();
      final parent = file.parent;
      if (!await parent.exists()) {
        await parent.create(recursive: true);
      }
      await file.writeAsString('uid=$uid\n'
          'channel=${channel ?? ''}\n', flush: true);
    } catch (_) {
      // best-effort persistence
    }
  }

  /// The persisted (uid, channel) pair, or null when absent/malformed.
  Future<({String uid, int? channel})?> load() async {
    try {
      final file = await fileFactory();
      if (!await file.exists()) return null;
      String? uid;
      int? channel;
      for (final line in await file.readAsLines()) {
        final trimmed = line.trim();
        if (trimmed.startsWith('uid=')) {
          uid = trimmed.substring(4).trim();
          if (uid.isEmpty) return null;
        } else if (trimmed.startsWith('channel=')) {
          channel = int.tryParse(trimmed.substring(8).trim());
        }
      }
      if (uid == null) return null;
      return (uid: uid, channel: channel);
    } catch (_) {
      return null;
    }
  }

  /// Remove the persisted target (explicit Stop / Clear Devices).
  Future<void> clear() async {
    try {
      final file = await fileFactory();
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {
      // best-effort
    }
  }
}
