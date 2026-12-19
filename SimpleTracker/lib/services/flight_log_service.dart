// services/flight_log_service.dart
import 'dart:async' show unawaited;
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';

import '../logic/v2/v2_events.dart';
import 'logging_service.dart';

/// Append-only CSV flight recorder, written next to the [LoggingService]
/// text log (same directory, paired `flight_<stamp>.csv` file name).
///
/// One row per observed sample so a flight can be plotted after the fact:
/// every EVT_TELEMETRY fix (lat/lon/alt/sats + the frame's RSSI) for EVERY
/// tracker — not just the selected one — the ground station's own
/// EVT_LOCAL_FIX, and every other RSSI-bearing event (discovery, channel
/// hit, pair status, voltage reply, LoRa RX, offline markers). The `kind`
/// column lets a plotting tool filter rows; an empty column means the
/// event kind does not carry that value.
class FlightLogService {
  FlightLogService(this._log, {Future<File> Function()? fileFactory})
      : _fileFactory = fileFactory;

  final LoggingService _log;
  final Future<File> Function()? _fileFactory;

  File? _logFile;

  /// Serialises file writes so concurrent record() calls don't interleave
  /// their output on the same line.
  Future<void> _writeChain = Future.value();

  static const String _header = 'ts_iso8601,ts_ms,kind,uid,ch,'
      'lat_deg,lon_deg,alt_m,sats,vbat_mv,rssi_dbm,detail';

  String? get currentLogPath => _logFile?.path;

  /// Create the CSV and write the header row. [sessionStamp] pairs the
  /// file with the text log of the same session; when absent (e.g. the
  /// text log failed to init) a fresh stamp is generated.
  Future<void> init({String? sessionStamp}) async {
    final stamp = sessionStamp ?? _generateStamp();
    final file = _fileFactory != null
        ? await _fileFactory()
        : File('${(await _getDirectory()).path}/flight_$stamp.csv');
    if (!await file.exists()) {
      await file.create(recursive: true);
    }
    _logFile = file;
    await _write(_header);
    // Cross-reference in the text log so a session's two files find
    // each other after the fact.
    unawaited(_log.info('Flight log started: ${file.path}'));
  }

  String _generateStamp() =>
      DateFormat('yyyy-MM-dd_HH-mm-ss').format(DateTime.now());

  /// Same placement rules as the text log: external storage on Android
  /// (user-visible), app documents elsewhere.
  Future<Directory> _getDirectory() async {
    if (Platform.isAndroid) {
      return await getExternalStorageDirectory() ??
          await getApplicationDocumentsDirectory();
    } else {
      return await getApplicationDocumentsDirectory();
    }
  }

  /// Append one data row (fire-and-forget, like [LoggingService]).
  void record({
    required String kind,
    String? uid,
    int? ch,
    double? lat,
    double? lon,
    double? alt,
    int? sats,
    int? vbatMv,
    int? rssi,
    String? detail,
  }) {
    final now = DateTime.now();
    final row = [
      now.toIso8601String(),
      now.millisecondsSinceEpoch,
      kind,
      uid,
      ch,
      lat,
      lon,
      alt,
      sats,
      vbatMv,
      rssi,
      detail,
    ].map(_csvField).join(',');
    unawaited(_write(row));
  }

  /// Map a decoded device event to its flight-log row. Called for EVERY
  /// event on the wire — selection filtering happens after capture, so
  /// the log is complete even when another tracker row is selected.
  void captureEvent(V2Event? e, {String? groundStationUid}) {
    if (e == null) return;
    if (e is TelemetryEvent) {
      final f = e.fix;
      record(
        kind: 'fix',
        uid: e.uid,
        lat: f.latitude,
        lon: f.longitude,
        alt: f.altitude,
        sats: f.numSatellites?.toInt(),
        rssi: e.rssi,
        detail: f.hasFix == true ? 'lock' : 'nofix',
      );
    } else if (e is LocalFixEvent) {
      final f = e.fix;
      record(
        kind: 'local_fix',
        uid: groundStationUid,
        lat: f.latitude,
        lon: f.longitude,
        alt: f.altitude,
        sats: f.numSatellites?.toInt(),
        detail: 'gs',
      );
    } else if (e is VoltageEvent) {
      record(kind: 'vbat', uid: e.uid, vbatMv: e.mv, rssi: e.rssi);
    } else if (e is LoraRxEvent) {
      record(kind: 'lora_rx', uid: e.uid, rssi: e.rssi, detail: 'len=${e.len}');
    } else if (e is DiscoveredEvent) {
      record(kind: 'discovered', uid: e.uid, rssi: e.rssi);
    } else if (e is ChannelHitEvent) {
      record(kind: 'ch_hit', uid: e.uid, ch: e.ch, rssi: e.rssi);
    } else if (e is PairStatusEvent) {
      record(
          kind: 'pair',
          uid: e.uid,
          rssi: e.rssi,
          detail: 'status=${e.statusCode}');
    } else if (e is OfflineEvent) {
      record(kind: 'offline', uid: e.uid, detail: 'age=${e.ageSeconds}s');
    }
    // DiscoveryDone / ChannelAuditDone / Overflow carry no sample data —
    // they stay in the text log only.
  }

  /// Wait for all queued rows to reach disk (tests, diagnostics).
  Future<void> flush() => _writeChain;

  Future<void> _write(String line) async {
    unawaited(_writeChain = _writeChain.then((_) async {
      try {
        final file = _logFile;
        if (file == null) return; // init failed — nowhere to write
        final sink = file.openWrite(mode: FileMode.append);
        sink.writeln(line);
        await sink.flush();
        await sink.close();
      } catch (e) {
        debugPrint('Flight log error: $e');
      }
    }));
  }

  /// Minimal CSV field escaping (RFC 4180): quote only when needed,
  /// double any embedded quotes.
  static String _csvField(Object? v) {
    if (v == null) return '';
    final s = v is String ? v : v.toString();
    final needsQuote =
        s.contains(',') || s.contains('"') || s.contains('\n');
    if (!needsQuote) return s;
    return '"${s.replaceAll('"', '""')}"';
  }
}
