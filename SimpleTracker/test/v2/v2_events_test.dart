import 'package:flutter_test/flutter_test.dart';
import 'package:gps_tracker/logic/v2/v2_events.dart';
import 'package:gps_tracker/logic/v2/v2_protocol.dart';


/// Event decode checks (spec §6.1). The Java reference exercises EVT_* decode
/// through the session/provider flows with no dedicated test class, so this
/// Dart-only suite pins the field layouts and the length guards explicitly.
void main() {
  // uid a1b2c3d4 on the wire is little-endian: D4 C3 B2 A1
  const uidBytes = <int>[0xD4, 0xC3, 0xB2, 0xA1];

  test('discovered decodes uid and signed rssi', () {
    final e = parseV2Event(V2Protocol.evtDiscovered, [...uidBytes, 0xB8]);
    expect(e, isA<DiscoveredEvent>());
    final d = e! as DiscoveredEvent;
    expect(d.uid, 'a1b2c3d4');
    expect(d.rssi, -72);
  });

  test('discoveryDone decodes count', () {
    final e = parseV2Event(V2Protocol.evtDiscoveryDone, [2]) as DiscoveryDoneEvent;
    expect(e.count, 2);
  });

  test('pairStatus decodes uid/status/rssi', () {
    final e = parseV2Event(
            V2Protocol.evtPairStatus, [...uidBytes, 0x00, 0xAF])
        as PairStatusEvent;
    expect(e.uid, 'a1b2c3d4');
    expect(e.statusCode, 0);
    expect(e.rssi, -81);
  });

  test('v2.1 channel events decode (spec §6.1)', () {
    // EVT_CHANNEL_HIT [ch u8][uid u32][rssi i8] — channel FIRST
    final hit = parseV2Event(
            V2Protocol.evtChannelHit, [0x02, ...uidBytes, 0xB8])
        as ChannelHitEvent;
    expect(hit.ch, 2);
    expect(hit.uid, 'a1b2c3d4');
    expect(hit.rssi, -72);
    // wrong length → dropped whole (§4.18 byte-exactness)
    expect(
        parseV2Event(V2Protocol.evtChannelHit, [0x02, ...uidBytes]), isNull);
    expect(parseV2Event(
        V2Protocol.evtChannelHit, [0x02, ...uidBytes, 0xB8, 0x00]), isNull);

    // EVT_CHANNEL_AUDIT_DONE [free_ch u8]
    final done = parseV2Event(V2Protocol.evtChannelAuditDone, [0x05])
        as ChannelAuditDoneEvent;
    expect(done.freeCh, 5);
    expect(parseV2Event(V2Protocol.evtChannelAuditDone, [5, 0]), isNull);
  });

  test('pair status 3 = NO_CHANNEL; unknown statuses degrade to null '
      '(§6 preamble: failed pair, never a throw)', () {
    expect(PairStatus.tryFrom(3), PairStatus.noChannel);
    expect(PairStatus.tryFrom(0), PairStatus.acked);
    expect(PairStatus.tryFrom(99), isNull);
    expect(() => PairStatus.tryFrom(255), returnsNormally);
  });

  test('telemetry requires exactly 24 bytes', () {
    // zero-packet telemetry: uid + rssi -72 + 19 zero bytes
    final body = [...uidBytes, 0xB8, ...List.filled(19, 0)];
    expect(parseV2Event(V2Protocol.evtTelemetry, body), isA<TelemetryEvent>());
    // one byte short is a device bug, not "no fix" → null
    expect(parseV2Event(V2Protocol.evtTelemetry, body.sublist(0, 23)), isNull);
    // one byte long → null
    expect(
      parseV2Event(V2Protocol.evtTelemetry, [...body, 0]),
      isNull,
    );
  });

  test('telemetry decodes the packed packet', () {
    // 48°07.038'N, 011°31.000'E, alt 545, 8 sats, fix quality 1
    final lat = 480703800;
    final lon = 113100000;
    final pkt = <int>[
      ...List.filled(4, 0), // time (unused here)
      ...[lat & 0xFF, (lat >> 8) & 0xFF, (lat >> 16) & 0xFF, (lat >> 24) & 0xFF],
      ...[lon & 0xFF, (lon >> 8) & 0xFF, (lon >> 16) & 0xFF, (lon >> 24) & 0xFF],
      0x21, 0x02, // alt 545 LE
      0xD5, 0x01, // geoid 469 LE
      8, 9, 1,
    ];
    final e = parseV2Event(V2Protocol.evtTelemetry, [...uidBytes, 0xB8, ...pkt])
        as TelemetryEvent;
    expect(e.uid, 'a1b2c3d4');
    expect(e.fix.hasFix, isTrue);
    expect(e.fix.latitude, closeTo(48 + 7.038 / 60.0, 1e-6));
  });

  test('voltage decodes uid/mv/rssi', () {
    final e = parseV2Event(
            V2Protocol.evtVoltage, [...uidBytes, 0x0A, 0x0F, 0xFC])
        as VoltageEvent;
    expect(e.uid, 'a1b2c3d4');
    expect(e.mv, 3850);
    expect(e.rssi, -4);
  });

  test('loraRx decodes uid/rssi/len/payload', () {
    final e = parseV2Event(V2Protocol.evtLoraRx,
            [...uidBytes, 0xC8, 0x02, 0xAA, 0xBB]) as LoraRxEvent;
    expect(e.uid, 'a1b2c3d4');
    expect(e.rssi, -56);
    expect(e.len, 2);
    expect(e.payload, [0xAA, 0xBB]);
    // declared length beyond the body → range error → dropped
    expect(
      parseV2Event(V2Protocol.evtLoraRx, [...uidBytes, 0xC8, 0x05, 0xAA]),
      isNull,
    );
  });

  test('offline decodes uid/age', () {
    final e = parseV2Event(V2Protocol.evtOffline, [...uidBytes, 0x0C, 0x00])
        as OfflineEvent;
    expect(e.uid, 'a1b2c3d4');
    expect(e.ageSeconds, 12);
  });

  test('overflow decodes dropped/lastEvtSeq', () {
    final e = parseV2Event(V2Protocol.evtOverflow, [0x02, 0x00, 0x07, 0x00])
        as OverflowEvent;
    expect(e.dropped, 2);
    expect(e.lastEvtSeq, 7);
  });

  test('localFix requires exactly 19 bytes and decodes to GpsFix', () {
    final body = <int>[
      ...List.filled(4, 0),
      ...List.filled(4, 0),
      ...List.filled(4, 0),
      0x21, 0x02, // alt 545
      0xD5, 0x01, // geoid 469
      9, 9, 1,
    ];
    final e = parseV2Event(V2Protocol.evtLocalFix, body);
    expect(e, isA<LocalFixEvent>());
    expect((e! as LocalFixEvent).fix.altitude, 545.0);
    expect(parseV2Event(V2Protocol.evtLocalFix, body.sublist(0, 18)), isNull);
  });

  test('unknown event id and truncated bodies are dropped', () {
    expect(parseV2Event(0xFF, uidBytes), isNull);
    // truncated discovered body (needs 5)
    expect(parseV2Event(V2Protocol.evtDiscovered, uidBytes.sublist(0, 3)),
        isNull);
    // truncated offline body (needs 6)
    expect(parseV2Event(V2Protocol.evtOffline, uidBytes), isNull);
  });
}
