// services/logging_service.dart
import 'dart:async' show unawaited;
import 'dart:collection';
import 'dart:io';
import 'package:path_provider/path_provider.dart';
import 'package:intl/intl.dart';
import 'package:flutter/foundation.dart';

/// Log severity levels.
enum LogLevel { debug, info, serial, warning, error }

/// A single structured log entry.
class LogEntry {
  final DateTime timestamp;
  final LogLevel level;
  final String message;

  LogEntry({
    required this.timestamp,
    required this.level,
    required this.message,
  });

  String get formatted {
    final ts = DateFormat('HH:mm:ss.SSS').format(timestamp);
    final tag = level.name.toUpperCase().padRight(7);
    return '$ts [$tag] $message';
  }

  @override
  String toString() => formatted;
}

/// Structured logging service with severity levels, file persistence,
/// and a fixed-size in-memory ring buffer for the terminal UI.
class LoggingService {
  /// Injectable file seam for tests; null → the platform log directory.
  LoggingService({Future<File> Function()? fileFactory})
      : _fileFactory = fileFactory;
  final Future<File> Function()? _fileFactory;

  File? _logFile;

  /// The filename stamp generated at init, shared with the paired
  /// flight CSV so one session's files group together.
  String? _sessionStamp;
  String? get sessionStamp => _sessionStamp;

  /// Serialises file writes so concurrent _append calls don't interleave.
  Future<void> _writeChain = Future.value();

  /// Maximum number of entries kept in memory.
  static const int maxBufferSize = 2000;

  /// Fixed-capacity ring buffer of recent log entries.
  final Queue<LogEntry> _buffer = Queue<LogEntry>();

  /// Read-only view of the in-memory log for the UI.
  List<String> get log =>
      _buffer.map((e) => e.formatted).toList(growable: false);

  /// Callback notified whenever a new entry is appended (for provider to
  /// call notifyListeners).
  VoidCallback? onNewEntry;

  Future<void> init() async {
    final timestamp = _generateFileTimestamp();
    _sessionStamp = timestamp;
    final file = _fileFactory != null
        ? await _fileFactory()
        : File('${(await _getLogDirectory()).path}/tracker_$timestamp.log');

    if (!await file.exists()) {
      await file.create(recursive: true);
    }

    _logFile = file;
  }

  String _generateFileTimestamp() {
    final now = DateTime.now();
    final formatter = DateFormat('yyyy-MM-dd_HH-mm-ss');
    return formatter.format(now);
  }

  Future<Directory> _getLogDirectory() async {
    if (Platform.isAndroid) {
      return await getExternalStorageDirectory() ??
          await getApplicationDocumentsDirectory();
    } else {
      return await getApplicationDocumentsDirectory();
    }
  }

  // ---------------------------------------------------------------------------
  // Convenience methods by level
  // ---------------------------------------------------------------------------

  Future<void> debug(String message) => _append(LogLevel.debug, message);
  Future<void> info(String message) => _append(LogLevel.info, message);
  Future<void> serial(String message) => _append(LogLevel.serial, message);
  Future<void> warning(String message) => _append(LogLevel.warning, message);
  Future<void> error(String message) => _append(LogLevel.error, message);

  /// Log a state transition.
  Future<void> state(String from, String to) =>
      _append(LogLevel.info, 'STATE: $from → $to');

  /// File-only serial capture (raw RX hex): appended to the log file but
  /// never pushed to the ring buffer or the on-screen Serial view — a
  /// burst of transport chunks must not flood the UI. The full byte
  /// stream is still captured in the file for post-hoc analysis.
  Future<void> raw(String message) =>
      _append(LogLevel.serial, message, toBuffer: false);

  // ---------------------------------------------------------------------------
  // Legacy compatibility
  // ---------------------------------------------------------------------------

  /// Append a raw string (legacy callers). Logged at [LogLevel.serial].
  Future<void> append(String line) => _append(LogLevel.serial, line);

  // ---------------------------------------------------------------------------
  // Core
  // ---------------------------------------------------------------------------

  Future<void> _append(LogLevel level, String message,
      {bool toBuffer = true}) async {
    final entry = LogEntry(
      timestamp: DateTime.now(),
      level: level,
      message: message,
    );

    // Ring buffer: drop oldest when full. File-only entries (raw RX hex)
    // skip the buffer and the UI notification entirely.
    if (toBuffer) {
      if (_buffer.length >= maxBufferSize) {
        _buffer.removeFirst();
      }
      _buffer.add(entry);

      // Notify UI
      onNewEntry?.call();
    }

    // Serialise file writes through a future chain so concurrent calls
    // cannot interleave their output on the same line. Fire-and-forget
    // (Java parity: writes run on a background executor and callers never
    // block on disk) — awaiting the chain here stalled the connect path
    // on slow phone storage (on-device finding).
    unawaited(_writeChain = _writeChain.then((_) async {
      try {
        if (_logFile == null) await init();
        final sink = _logFile!.openWrite(mode: FileMode.append);
        sink.writeln(entry.formatted);
        await sink.flush();
        await sink.close();
      } catch (e) {
        debugPrint('Logging error: $e');
      }
    }));
  }

  Future<void> clearLog() async {
    _buffer.clear();
    // Wait for any in-flight writes to finish before truncating
    await _writeChain;
    if (_logFile != null && await _logFile!.exists()) {
      await _logFile!.writeAsString('');
    }
  }

  /// Wait for all queued writes to reach disk (tests, diagnostics).
  Future<void> flush() => _writeChain;

  String? get currentLogPath => _logFile?.path;
}
