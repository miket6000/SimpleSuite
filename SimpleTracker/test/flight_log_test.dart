import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gps_tracker/logic/v2/v2_events.dart';
import 'package:gps_tracker/models/gps_fix.dart';
import 'package:gps_tracker/services/flight_log_service.dart';
import 'package:gps_tracker/services/ground_station_service.dart';
import 'package:gps_tracker/services/logging_service.dart';
import 'package:gps_tracker/services/serial_transport.dart';

/// The CSV flight recorder: one row per fix / RSSI observation so a
/// flight can be plotted after the fact. Covers the row format, the
/// event→row mapping (including pre-selection capture semantics), CSV
/// escaping, and the raw serial hex capture (file-only RX, visible TX).

GpsFix _fix({double? lat, double? lon, double? alt, int? sats}) => GpsFix(
    hasFix: lat != null,
    timestamp: null,
    latitude: lat,
    longitude: lon,
    altitude: alt,
    numSatellites: sats);

Future<FlightLogService> _service(Directory dir,
    [String name = 'flight.csv']) async {
  final svc = FlightLogService(LoggingService(fileFactory: () async => File('t.log')),
      fileFactory: () async => File('${dir.path}/$name'));
  await svc.init();
  return svc;
}

Future<List<String>> _rows(File file) async =>
    (await file.readAsString()).trim().split('\n');

void main() {
  test('header written at init, rows append in call order', () async {
    final dir = await Directory.systemTemp.createTemp('flightlog');
    final svc = await _service(dir);
    await svc.flush();

    svc.record(kind: 'fix', uid: 'aa', rssi: -79);
    svc.record(kind: 'vbat', uid: 'bb', vbatMv: 3870);
    await svc.flush();

    final rows = await _rows(File(svc.currentLogPath!));
    expect(rows[0],
        'ts_iso8601,ts_ms,kind,uid,ch,lat_deg,lon_deg,alt_m,sats,vbat_mv,rssi_dbm,detail');
    // 12 columns per row, event values land in their own columns
    expect(rows[1].split(',').length, 12);
    expect(rows[1], contains(',fix,aa,,,'));
    expect(rows[1], endsWith(',-79,'));
    expect(rows[2], contains(',vbat,bb,,,'));
    expect(rows[2], contains(',3870,'));
  });

  test('telemetry fix row carries position, sats and RSSI', () async {
    final dir = await Directory.systemTemp.createTemp('flightlog');
    final svc = await _service(dir);
    await svc.flush();

    svc.captureEvent(
        TelemetryEvent('d0f85e68', -79,
            _fix(lat: -37.6666, lon: 175.9132, alt: 123, sats: 9)),
        groundStationUid: '0a1b2c3d');
    await svc.flush();

    final rows = await _rows(File(svc.currentLogPath!));
    expect(rows[1], contains(',fix,d0f85e68,,-37.6666,175.9132,123.0,9,,-79,lock'));
  });

  test('a no-fix telemetry frame is still recorded (empty position)',
      () async {
    final dir = await Directory.systemTemp.createTemp('flightlog');
    final svc = await _service(dir);
    await svc.flush();

    svc.captureEvent(TelemetryEvent('d0f85e68', -101, _fix()));
    await svc.flush();

    final rows = await _rows(File(svc.currentLogPath!));
    expect(rows[1], contains(',fix,d0f85e68,'));
    expect(rows[1], endsWith(',-101,nofix'));
  });

  test('local fix records under the ground-station uid, no rssi', () async {
    final dir = await Directory.systemTemp.createTemp('flightlog');
    final svc = await _service(dir);
    await svc.flush();

    svc.captureEvent(
        LocalFixEvent(_fix(lat: -37.67, lon: 175.91, alt: 60, sats: 7)),
        groundStationUid: '0a1b2c3d');
    await svc.flush();

    final rows = await _rows(File(svc.currentLogPath!));
    expect(
        rows[1], contains(',local_fix,0a1b2c3d,,-37.67,175.91,60.0,7,,,gs'));

    // and without a GS uid the column stays empty, not "unknown"
    svc.captureEvent(LocalFixEvent(_fix()));
    await svc.flush();
    final rows2 = await _rows(File(svc.currentLogPath!));
    expect(rows2[2].split(',')[3], '');
  });

  test('every RSSI-bearing event kind gets a row', () async {
    final dir = await Directory.systemTemp.createTemp('flightlog');
    final svc = await _service(dir);
    await svc.flush();

    svc.captureEvent(DiscoveredEvent('aabbccdd', -72));
    svc.captureEvent(ChannelHitEvent(3, 'aabbccdd', -88));
    svc.captureEvent(PairStatusEvent('aabbccdd', 2, -90));
    svc.captureEvent(LoraRxEvent('aabbccdd', -85, 8, List.filled(8, 0)));
    svc.captureEvent(OfflineEvent('aabbccdd', 12));
    // sample-free events stay out of the CSV
    svc.captureEvent(DiscoveryDoneEvent(1));
    svc.captureEvent(ChannelAuditDoneEvent(5));
    svc.captureEvent(OverflowEvent(0, 3));
    svc.captureEvent(null);
    await svc.flush();

    final rows = await _rows(File(svc.currentLogPath!));
    expect(rows.length, 6); // header + 5 records
    expect(rows[1], contains('discovered,aabbccdd'));
    expect(rows[1], endsWith(',-72,'));
    expect(rows[2], contains(',ch_hit,aabbccdd,3,'));
    expect(rows[2], endsWith(',-88,'));
    expect(rows[3], contains(',pair,aabbccdd,'));
    expect(rows[3], endsWith(',-90,status=2'));
    expect(rows[4], contains(',lora_rx,aabbccdd,'));
    expect(rows[4], endsWith(',-85,len=8'));
    expect(rows[5], contains(',offline,aabbccdd'));
    expect(rows[5], endsWith(',age=12s'));
  });

  test('detail fields with commas/quotes are CSV-escaped', () async {
    final dir = await Directory.systemTemp.createTemp('flightlog');
    final svc = await _service(dir);
    await svc.flush();

    svc.record(kind: 'x', detail: 'a,"b",c');
    await svc.flush();

    final rows = await _rows(File(svc.currentLogPath!));
    expect(rows[1], endsWith(',"a,""b"",c"'));
  });

  test('raw serial RX hex goes to the file but not the ring buffer',
      () async {
    final dir = await Directory.systemTemp.createTemp('flightlog');
    final logFile = File('${dir.path}/session.log');
    final log = LoggingService(fileFactory: () async => logFile);
    await log.init();
    await log.flush();

    await log.raw('< RX 4 B: A5 5A 02 01');
    await log.serial('> HELLO caps=0x0007');
    await log.flush();

    final text = await logFile.readAsString();
    expect(text, contains('A5 5A 02 01'));
    expect(text, contains('> HELLO'));
    // file-only entries are invisible in the UI view
    expect(log.log.length, 1);
    expect(log.log.first, contains('> HELLO'));
  });

  test('adapter taps: TX hex is visible, RX hex is file-only', () async {
    final dir = await Directory.systemTemp.createTemp('flightlog');
    final logFile = File('${dir.path}/session.log');
    final log = LoggingService(fileFactory: () async => logFile);
    await log.init();

    final transport = _FakeTransport();
    final adapter = V2SessionTransportAdapter(transport, log);
    adapter.onDataReceived((_) {});

    adapter.send([0xA5, 0x5A, 0x02]);
    transport.deliver([0x21, 0x01, 0xFF]);
    await log.flush();

    final text = await logFile.readAsString();
    expect(text, contains('> TX 3 B: A5 5A 02'));
    expect(text, contains('< RX 3 B: 21 01 FF'));
    expect(log.log.length, 1); // only the TX line reaches the UI view
  });

  test('v2HexDump formats uppercase space-separated pairs', () {
    expect(v2HexDump([0xA5, 0x5a, 0x02, 0x0f]), 'A5 5A 02 0F');
    expect(v2HexDump([]), '');
  });
}

class _FakeTransport implements SerialTransport {
  void Function(List<int> data)? _listener;

  void deliver(List<int> data) => _listener?.call(data);

  @override
  void onDataReceived(void Function(List<int> data) listener) =>
      _listener = listener;

  @override
  void send(List<int> data) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
