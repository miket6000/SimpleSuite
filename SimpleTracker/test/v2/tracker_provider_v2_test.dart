import 'package:flutter_test/flutter_test.dart';
import 'package:gps_tracker/logic/v2/v2_protocol.dart';
import 'package:gps_tracker/models/app_state.dart';
import 'package:gps_tracker/providers/tracker_provider.dart';

import 'fake_v2_device.dart';

/// Phase 6.3 provider flows against a scripted v2 device (async events).
/// Port of the Java TrackerProviderV2Test (7 scenarios).
const uidB = 'ecceb7e8';
const uidC = '11223344';

List<int> le32(int v) =>
    [v & 0xFF, (v >> 8) & 0xFF, (v >> 16) & 0xFF, (v >> 24) & 0xFF];

FakeV2Device makeFake({int infoVbat = 0, int? frequencyHz, int caps = 0x0B}) {
  final fake = FakeV2Device();
  // caps must be set BEFORE uid (the HELLO payload is built in the setter)
  fake.caps = caps;
  fake.uid = 'd0f85e68';
  // INFO: 16-B payload [freq4][sf][bw][cr][pwr][mode][vbat2][uptime4][fw]
  final info = List<int>.filled(16, 0);
  info[0] = 0x00;
  info[1] = 0x50;
  info[2] = 0xDE;
  info[3] = 0x19;
  info[4] = 9;
  info[5] = 4;
  info[6] = 1;
  info[7] = 14;
  info[8] = 2;
  fake.onCommand(V2Protocol.opInfo, info, const []);
  fake.onCommand(V2Protocol.opSubsRead, [0], const []);
  // SETTINGS_GET one-shot table: [n][key u8][value u32 LE]×n — 'b' = 4,
  // plus an optional explicit 'f' so tests can drive the pair-channel
  // label derivation (default: no 'f' row → the compiled default
  // 434000000 stays, i.e. CH0 on the preset grid).
  final table = <int>[frequencyHz != null ? 2 : 1];
  if (frequencyHz != null) {
    table.addAll([0x66, ...le32(frequencyHz)]); // 'f'
  }
  table.addAll([0x62, 4, 0, 0, 0]); // 'b' = 4
  fake.onCommand(V2Protocol.opSettingsGet, table, const []);
  return fake;
}

/// Connected provider: HELLO + INFO + SUBS_READ + SETTINGS_GET answered.
Future<TrackerProvider> connectProvider(FakeV2Device fake) async {
  final provider = TrackerProvider(transport: fake);
  provider.selectPort('/dev/fake0');
  await provider.connect();
  expect(provider.isConnected, isTrue);
  return provider;
}

List<int> evtDiscovered(String uidHex) {
  final out = <int>[V2Protocol.evtDiscovered, ..._uidBytes(uidHex)];
  out.add(0xB8);
  return out;
}

List<int> evtDiscoveryDone(int count) =>
    [V2Protocol.evtDiscoveryDone, count];

/// How many DISCOVER commands the fake has received (re-arm counting).
int discoverCount(FakeV2Device fake) => fake.sentFrames
    .where((f) => (f[8] & 0xFF) == V2Protocol.opDiscover)
    .length;

List<int> evtPairStatus(String uidHex, int status) {
  // spec 6.1: [ev][uid u32][status u8][rssi i8] = 7 bytes
  final out = <int>[V2Protocol.evtPairStatus, ..._uidBytes(uidHex)];
  out.addAll([status, 0xD8]);
  return out;
}

/// spec 6.1 v2.1: [ev][ch u8][uid u32][rssi i8] — the channel comes FIRST
List<int> evtChannelAuditDone(int freeCh) =>
    [V2Protocol.evtChannelAuditDone, freeCh & 0xFF];

List<int> evtChannelHit(int ch, String uidHex, {int rssi = 0xD8}) {
  return [
    V2Protocol.evtChannelHit,
    ch,
    ..._uidBytes(uidHex),
    rssi,
  ];
}

List<int> evtTelemetry(String uidHex) {
  // [ev][uid][rssi][19 B zero packet] — no fix, enough for the flow test
  final out = <int>[V2Protocol.evtTelemetry, ..._uidBytes(uidHex), 0xD8];
  out.addAll(List.filled(19, 0));
  return out;
}

List<int> evtOffline(String uidHex, int age) {
  final out = <int>[V2Protocol.evtOffline, ..._uidBytes(uidHex)];
  out.addAll([age & 0xFF, (age >> 8) & 0xFF]);
  return out;
}

List<int> gpsPacket() {
  // 12:34:56, 45°32.12345'N, 174°46.54321'E, alt 120, 9 sats, fix
  List<int> le32(int v) =>
      [v & 0xFF, (v >> 8) & 0xFF, (v >> 16) & 0xFF, (v >> 24) & 0xFF];
  List<int> le16(int v) => [v & 0xFF, (v >> 8) & 0xFF];
  return [
    ...le32(12 * 3600 + 34 * 60 + 56),
    ...le32(453212345),
    ...le32(1744654321),
    ...le16(120),
    ...le16(41),
    9, 12, 1,
  ];
}

List<int> evtLocalFix() =>
    [V2Protocol.evtLocalFix, ...gpsPacket()];

/// EVT_TELEMETRY carrying a full fix packet (position + fix bit set) —
/// the CR-3 compact frame the registry's last-known position comes from.
List<int> evtTelemetryFix(String uidHex) {
  final out = <int>[V2Protocol.evtTelemetry, ..._uidBytes(uidHex), 0xD8];
  out.addAll(gpsPacket());
  return out;
}

List<int> _uidBytes(String uidHex) {
  final out = List<int>.filled(4, 0);
  for (var i = 0; i < 4; i++) {
    out[3 - i] = int.parse(uidHex.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return out;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('connect flows to idle after HELLO sequence', () async {
    final fake = makeFake();
    final provider = await connectProvider(fake);
    expect(provider.state, TrackerState.idle);
    expect(provider.groundStationUid, 'd0f85e68');
    // GAP L: caps bit 3 set → the uid=0 LOCAL_FIX_STREAM pseudo-row is
    // subscribed during connect
    final subscribeArgs = fake.sentFrames
        .where((f) => (f[8] & 0xFF) == V2Protocol.opSubscribe)
        .toList();
    expect(subscribeArgs, hasLength(1));
    expect(subscribeArgs.first.sublist(9, 14), [0, 0, 0, 0, 0x02]);
    provider.dispose();
  });

  test('discovery done re-arms the window until stopped (continuous scan)',
      () async {
    final fake = makeFake();
    final provider = await connectProvider(fake);
    // DISCOVER cmd → RSP_OK then EVT_DISCOVERED + EVT_DISCOVERY_DONE
    fake.onCommand(V2Protocol.opDiscover, const [],
        [evtDiscovered(uidB), evtDiscoveryDone(1)]);
    await provider.startScan();
    // Devices are found and kept, but the scan does NOT close: the
    // provider re-arms the window on every EVT_DISCOVERY_DONE.
    await pumpUntil(
        fake, () async => provider.discoveredDevices.containsKey(uidB));
    expect(provider.state, TrackerState.scanning);
    final afterFirstWindow = discoverCount(fake);
    await pumpUntil(
        fake, () async => discoverCount(fake) > afterFirstWindow);
    expect(provider.state, TrackerState.scanning);
    // Stop ends the scan and cancels the device-side window.
    await provider.stopScan();
    expect(provider.state, TrackerState.idle);
    expect(
        fake.sentFrames
            .any((f) => (f[8] & 0xFF) == V2Protocol.opDiscoverCancel),
        isTrue);
    // No further re-arms after the stop (a pending re-arm must cancel
    // itself, not leave a window running behind an idle UI).
    final afterStop = discoverCount(fake);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    fake.pump();
    expect(discoverCount(fake), afterStop);
    provider.dispose();
  });

  test('subscribe AUTO_PAIR flows to tracking on pair status', () async {
    final fake = makeFake();
    final provider = await connectProvider(fake);
    fake.onCommand(V2Protocol.opDiscover, const [],
        [evtDiscovered(uidB), evtDiscoveryDone(1)]);
    await provider.startScan();
    while (!provider.discoveredDevices.containsKey(uidB)) {
      fake.pump();
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    // SUBSCRIBE AUTO_PAIR → RSP_OK → EVT_PAIR_STATUS ACKED
    fake.onCommand(V2Protocol.opSubscribe, const [],
        [evtPairStatus(uidB, 0)]);
    await provider.selectRemoteUID(uidB);
    // Selecting a tracker stops the continuous scan: the device-side
    // window is cancelled before SUBSCRIBE.
    expect(
        fake.sentFrames
            .any((f) => (f[8] & 0xFF) == V2Protocol.opDiscoverCancel),
        isTrue);
    final afterSelect = discoverCount(fake);
    final deadline = DateTime.now().add(const Duration(seconds: 6));
    while (provider.state != TrackerState.listening) {
      fake.pump();
      await Future<void>.delayed(const Duration(milliseconds: 5));
      if (DateTime.now().isAfter(deadline)) {
        fail('pair status did not complete the flow: ${provider.state}');
      }
    }
    expect(provider.selectedRemoteUID, uidB);
    // The scan stays stopped during pairing (no further re-arms).
    await Future<void>.delayed(const Duration(milliseconds: 50));
    fake.pump();
    expect(discoverCount(fake), afterSelect);
    provider.dispose();
  });

  test('paired device shows its channel, unpaired keeps the placeholder',
      () async {
    final fake = makeFake();
    final provider = await connectProvider(fake);
    fake.onCommand(V2Protocol.opDiscover, const [], [
      evtDiscovered(uidB),
      evtDiscovered(uidC),
      evtDiscoveryDone(2),
    ]);
    await provider.startScan();
    await pumpUntil(
        fake,
        () async =>
            provider.discoveredDevices.containsKey(uidB) &&
            provider.discoveredDevices.containsKey(uidC));
    // Discovery-owned devices carry no channel data (EVT_DISCOVERED is
    // uid+rssi only) → the sidebar row keeps the 'CH—' placeholder.
    expect(provider.discoveredDevices[uidB]!.channelLabel, 'CH—');
    expect(provider.discoveredDevices[uidC]!.channelLabel, 'CH—');
    // SUBSCRIBE AUTO_PAIR → RSP_OK → EVT_PAIR_STATUS ACKED
    fake.onCommand(V2Protocol.opSubscribe, const [],
        [evtPairStatus(uidB, 0)]);
    await provider.selectRemoteUID(uidB);
    await pumpUntil(
        fake, () async => provider.state == TrackerState.listening);
    // The firmware pairs against the GS's CURRENT settings; the fake
    // never sent an 'f' row, so the compiled default 434000000 applies —
    // CH0, the discovery channel. Truthful, not a placeholder.
    expect(provider.discoveredDevices[uidB]!.channelLabel, 'CH0');
    // The unselected device was never paired: still no channel.
    expect(provider.discoveredDevices[uidC]!.channelLabel, 'CH—');
    provider.dispose();
  });

  test('pair channel label falls back to MHz off the preset grid',
      () async {
    // 434.550 MHz is between the 200 kHz grid points (434.4 / 434.6):
    // the pair must label the frequency, not a fabricated channel.
    final fake = makeFake(frequencyHz: 434550000);
    final provider = await connectProvider(fake);
    fake.onCommand(V2Protocol.opDiscover, const [],
        [evtDiscovered(uidB), evtDiscoveryDone(1)]);
    await provider.startScan();
    await pumpUntil(
        fake, () async => provider.discoveredDevices.containsKey(uidB));
    fake.onCommand(V2Protocol.opSubscribe, const [],
        [evtPairStatus(uidB, 0)]);
    await provider.selectRemoteUID(uidB);
    await pumpUntil(
        fake, () async => provider.state == TrackerState.listening);
    expect(provider.discoveredDevices[uidB]!.channelLabel, '434.55 MHz');
    provider.dispose();
  });

  test('subscribe acked with no pair status stays pairing (no wedge)',
      () async {
    final fake = makeFake();
    final provider = await connectProvider(fake);
    fake.onCommand(V2Protocol.opDiscover, const [],
        [evtDiscovered(uidB), evtDiscoveryDone(1)]);
    await provider.startScan();
    while (!provider.discoveredDevices.containsKey(uidB)) {
      fake.pump();
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    // SUBSCRIBE ACKed but NO EVT_PAIR_STATUS ever → must stay PAIRING
    fake.onCommand(V2Protocol.opSubscribe, const [], const []);
    await provider.selectRemoteUID(uidB);
    expect(provider.state, TrackerState.connecting);
    // and the provider keeps working (no wedged state task)
    await provider.stopScan();
    provider.dispose();
  });

  test('telemetry and offline render through the provider', () async {
    final fake = makeFake();
    final provider = await connectProvider(fake);
    fake.onCommand(V2Protocol.opDiscover, const [],
        [evtDiscovered(uidB), evtDiscoveryDone(1)]);
    await provider.startScan();
    while (!provider.discoveredDevices.containsKey(uidB)) {
      fake.pump();
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    fake.onCommand(V2Protocol.opSubscribe, const [],
        [evtPairStatus(uidB, 0)]);
    await provider.selectRemoteUID(uidB);
    while (provider.state != TrackerState.listening) {
      fake.pump();
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    // telemetry stream: provider renders it (state stays TRACKING)
    fake.queueFrame(V2Protocol.typeEvt, 7, evtTelemetry(uidB));
    while (provider.telemetry == null) {
      fake.pump();
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(provider.telemetry!.remoteId, uidB);
    // offline: the provider marks the row stale (uid selected)
    fake.queueFrame(V2Protocol.typeEvt, 8, evtOffline(uidB, 10));
    while (provider.isRemoteOnline) {
      fake.pump();
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(provider.isRemoteOnline, isFalse);
    provider.dispose();
  });

  test('local fix streams and renders into telemetry', () async {
    final fake = makeFake();
    final provider =
        await connectProvider(fake); // connect subscribes uid=0 flags=2
    fake.queueFrame(V2Protocol.typeEvt, 20, evtLocalFix());
    while (!(provider.telemetry?.localFix != null)) {
      fake.pump();
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    final f = provider.telemetry!.localFix!;
    expect(f.hasFix, isTrue);
    // 45°32.12345' = 45 + 32.12345/60 = 45.53539083...
    expect(f.latitude, closeTo(45.5353908, 1e-5));
    expect(f.longitude, closeTo(174.7757201, 1e-5));
    expect(f.altitude, 120.0);
    expect(f.numSatellites, 9);
    // GAP L: a lone local fix surfaces with remoteId == null
    expect(provider.telemetry!.remoteId, isNull);
    provider.dispose();
  });

  test('tracker registry records sightings, positions and the ground station',
      () async {
    final fake = makeFake();
    final provider = await connectProvider(fake);
    final registry = provider.registry;

    // EVT_LOCAL_FIX → the ground station's own record (HELLO uid)
    fake.queueFrame(V2Protocol.typeEvt, 20, evtLocalFix());
    await pumpUntil(fake,
        () async => registry.recordFor('d0f85e68')?.hasPosition == true);
    final gs = registry.recordFor('d0f85e68')!;
    expect(gs.isGroundStation, isTrue);
    expect(gs.lastLatitude, closeTo(45.5353908, 1e-5));
    expect(gs.lastLongitude, closeTo(174.7757201, 1e-5));
    expect(gs.lastAltitude, 120.0);
    expect(gs.lastSeen, isNotNull);

    // Channel-audit hit: a tracker paired elsewhere is recorded with its
    // channel even though it was never discovered or selected.
    fake.queueFrame(V2Protocol.typeEvt, 21, evtChannelHit(9, uidB));
    await pumpUntil(fake, () async => registry.channelFor(uidB) == 9);
    expect(registry.recordFor(uidB)!.lastSeen, isNotNull);

    // Selecting it (channel known → listen-only attach) and receiving
    // telemetry records the last known position — the data that keeps a
    // lost tracker on the map.
    await provider.selectRemoteUID(uidB);
    expect(provider.isListenOnly, isTrue);
    fake.queueFrame(V2Protocol.typeEvt, 22, evtTelemetryFix(uidB));
    await pumpUntil(fake,
        () async => registry.recordFor(uidB)?.hasPosition == true);
    final tracker = registry.recordFor(uidB)!;
    expect(tracker.lastLatitude, closeTo(45.5353908, 1e-5));
    expect(tracker.lastLongitude, closeTo(174.7757201, 1e-5));
    expect(tracker.lastAltitude, 120.0);

    // Tracker offline, then the ground station unplugged: nothing resets
    // the records — the last known data is what the map falls back to.
    fake.queueFrame(V2Protocol.typeEvt, 23, evtOffline(uidB, 10));
    fake.fireOnDone();
    await pumpUntil(fake, () async => provider.state == TrackerState.disconnected);
    expect(registry.recordFor(uidB)!.hasPosition, isTrue);
    expect(registry.recordFor('d0f85e68')!.hasPosition, isTrue);
    provider.dispose();
  });

  test('telemetry from unselected uid does not render', () async {
    final fake = makeFake();
    final provider = await connectProvider(fake);
    // a device-side row we never selected streams telemetry: the single
    // slot must NOT adopt it (no fix confirmed, no tiles flip)
    fake.queueFrame(V2Protocol.typeEvt, 30, evtTelemetry('00001111'));
    fake.pump();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    fake.pump();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    fake.pump();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(provider.telemetry, isNull);
    expect(provider.state, TrackerState.idle);
    provider.dispose();
  });

  test('mid-connect disconnect does not wedge the provider in IDLE',
      () async {
    // G3 gate regression: the transport can drop while connect() is parked
    // at an await (settings load). The connect continuation must not
    // transition to IDLE over a dead session.
    final fake = makeFake();
    fake.silence(V2Protocol.opSettingsGet); // park connect at SETTINGS_GET
    final provider = TrackerProvider(transport: fake);
    provider.selectPort('/dev/fake0');
    final connecting = provider.connect();
    // let the connect reach the parked await, then kill the transport
    await Future<void>.delayed(const Duration(milliseconds: 100));
    await fake.closePort();
    // simulate the disconnect latch the real transport fires
    fake.fireOnDone();
    await connecting;
    // wait out the silent SETTINGS_GET budget before asserting
    await Future<void>.delayed(const Duration(seconds: 6));
    expect(provider.state, isNot(TrackerState.idle),
        reason: 'dead session must not render as Connected–Idle');
    expect(provider.isConnected, isFalse);
    provider.dispose();
  }, timeout: const Timeout(Duration(seconds: 15)));
  // (v2.1 tests appended below)
const uidForeign = 'a1b2c3d4';

int radioConfigCount(FakeV2Device fake) => fake.sentFrames
    .where((f) => (f[8] & 0xFF) == V2Protocol.opRadioConfig)
    .length;

/// The args of the LAST RADIO_CONFIG frame: [freq u32][sf][bw][cr][pwr]
/// (frame = 8 B header + opcode + args + 2 B CRC, per spec §3)
List<int> lastRadioConfig(FakeV2Device fake) {
  final f = fake.sentFrames
      .lastWhere((f) => (f[8] & 0xFF) == V2Protocol.opRadioConfig);
  final plen = f[6] | (f[7] << 8);
  return f.sublist(9, 9 + plen - 1); // minus the opcode byte
}

int unsubscribeCount(FakeV2Device fake) => fake.sentFrames
    .where((f) => (f[8] & 0xFF) == V2Protocol.opUnsubscribe)
    .length;

test('channel hit records a foreign tracker with its channel', () async {
  final fake = makeFake(caps: 0x1B);
  final provider = await connectProvider(fake);
  // our own pair flow sweeps: the audit hears a foreign pair on CH7 and
  // then finds CH2 free for us
  fake.onCommand(V2Protocol.opDiscover, const [],
      [evtDiscovered(uidB), evtDiscoveryDone(1)]);
  await provider.startScan();
  await pumpUntil(
      fake, () async => provider.discoveredDevices.containsKey(uidB));
  fake.onCommand(V2Protocol.opSubscribe, const [], [
    evtChannelHit(7, uidForeign),
    evtChannelHit(2, uidB),
    evtPairStatus(uidB, 0),
  ], _uidBytes(uidB)); // only B's AUTO_PAIR subscribe
  await provider.selectRemoteUID(uidB);
  await pumpUntil(
      fake, () async => provider.state == TrackerState.listening);
  // the chosen-channel hit is our pair's channel truth
  expect(provider.discoveredDevices[uidB]!.channelName, 'CH2');
  expect(provider.discoveredDevices[uidB]!.isPaired, isTrue);
  expect(provider.discoveredDevices[uidB]!.pairedElsewhere, isFalse);
  // the foreign hit created a row that was never DISCOVERED, with the
  // channel truth and the paired-elsewhere model
  final foreign = provider.discoveredDevices[uidForeign]!;
  expect(foreign.channelName, 'CH7');
  expect(foreign.isPaired, isFalse);
  expect(foreign.pairedElsewhere, isTrue);
  provider.dispose();
});

test('listen-only: radio config to the preset channel + subscribe flags=0',
    () async {
  final fake = makeFake(caps: 0x1B);
  final provider = await connectProvider(fake);
  fake.onCommand(V2Protocol.opDiscover, const [],
      [evtDiscovered(uidB), evtDiscoveryDone(1)]);
  await provider.startScan();
  await pumpUntil(
      fake, () async => provider.discoveredDevices.containsKey(uidB));
  // our own pair sweeps: the audit hears the foreign C on CH7, chooses
  // CH2 for us; the foreign hit row is what we then listen to
  fake.onCommand(V2Protocol.opSubscribe, const [], [
    evtChannelHit(7, uidForeign),
    evtChannelHit(2, uidB),
    evtPairStatus(uidB, 0),
  ], _uidBytes(uidB));
  await provider.selectRemoteUID(uidB);
  await pumpUntil(
      fake, () async => provider.state == TrackerState.listening);
  final cfgCount = radioConfigCount(fake);
  final subCount = fake.sentFrames
      .where((f) => (f[8] & 0xFF) == V2Protocol.opSubscribe)
      .length;

  // now listen to the foreign tracker: RADIO_CONFIG to CH7's preset
  // (434.000 + 7×200 kHz, SF10/BW125, CR-2.1), then SUBSCRIBE flags=0 — no pair.
  // The C subscribe has no script: the fake answers a plain RSP_OK.
  await provider.selectRemoteUID(uidForeign);
  await pumpUntil(
      fake, () async => provider.state == TrackerState.listening);
  expect(provider.isListenOnly, isTrue);
  expect(provider.listenOnlyUid, uidForeign);
  expect(provider.listenOnlyChannel, 7);
  expect(radioConfigCount(fake), cfgCount + 1);
  final cfg = lastRadioConfig(fake);
  final freq =
      434000000 + 7 * 200000; // §9.1: CH7 = 435.4 MHz
  final freqLe = [freq & 0xFF, (freq >> 8) & 0xFF, (freq >> 16) & 0xFF,
      (freq >> 24) & 0xFF];
  expect(cfg, [...freqLe, 10, 4, 1, 22]); // settings cr/power carried; bw 4 (CR-2.1)
  final subs = fake.sentFrames
      .where((f) => (f[8] & 0xFF) == V2Protocol.opSubscribe)
      .toList();
  expect(subs.length, subCount + 1);
  expect(subs.last.sublist(9, 14), [..._uidBytes(uidForeign), 0x00]);
  // the user-facing state says listening, not tracking
  expect(provider.state.displayName, 'Listening');
  provider.dispose();
});

test('listen-only suppresses VOLTAGE_REQ (strict no-interference)',
    () async {
  final fake = makeFake(caps: 0x1B);
  final provider = await connectProvider(fake);
  fake.onCommand(V2Protocol.opDiscover, const [],
      [evtDiscovered(uidB), evtDiscoveryDone(1)]);
  await provider.startScan();
  await pumpUntil(
      fake, () async => provider.discoveredDevices.containsKey(uidB));
  fake.onCommand(V2Protocol.opSubscribe, const [], [
    evtChannelHit(7, uidForeign),
    evtChannelHit(2, uidB),
    evtPairStatus(uidB, 0),
  ], _uidBytes(uidB));
  await provider.selectRemoteUID(uidB);
  await pumpUntil(
      fake, () async => provider.state == TrackerState.listening);
  await provider.selectRemoteUID(uidForeign);
  await pumpUntil(
      fake, () async => provider.state == TrackerState.listening);
  // CR-3: the voltage-REQUEST path is gone (battery rides every
  // TELEMETRY_COMPACT) — no VOLTAGE_REQ opcode may ever be sent, for a
  // listen-only device or any other.
  expect(
      fake.sentFrames
          .where((f) => (f[8] & 0xFF) == V2Protocol.opVoltageReq),
      isEmpty);
  provider.dispose();
});

test('unknown-channel listen after a listen-only detaches and pairs', () async {
    // CR-4 unified model: a KNOWN channel (C on CH7, B on CH2 from the
    // audit hits) listens via tune+flags=0 with NO pair; an UNKNOWN
    // channel (D, discovered only) listens via the invisible AUTO_PAIR
    // flow - which first detaches the listen-only (radio restore).
    final fake = makeFake(caps: 0x1B);
    final provider = await connectProvider(fake);
    const uidD = 'dddeeeff';
    fake.onCommand(V2Protocol.opDiscover, const [], [
      evtDiscovered(uidB),
      evtDiscovered(uidC),
      evtDiscovered(uidD),
      evtDiscoveryDone(3),
    ]);
    await provider.startScan();
    await pumpUntil(
        fake,
        () async =>
            provider.discoveredDevices.containsKey(uidD) &&
            provider.discoveredDevices.containsKey(uidC));
    // pair our own B first: the sweep hears the foreign C on CH7 and
    // chooses CH2 for us - B's channel becomes KNOWN
    fake.onCommand(V2Protocol.opSubscribe, const [], [
      evtChannelHit(7, uidC),
      evtChannelHit(2, uidB),
      evtPairStatus(uidB, 0),
    ], _uidBytes(uidB));
    await provider.selectRemoteUID(uidB);
    await pumpUntil(
        fake, () async => provider.state == TrackerState.listening);
    // listen to C on CH7 (known channel: tune + flags=0, no pair)
    await provider.selectRemoteUID(uidC);
    await pumpUntil(
        fake, () async => provider.state == TrackerState.listening);
    // then listen to D (UNKNOWN channel): the detach restores the radio
    // and the invisible AUTO_PAIR flow runs
    fake.onCommand(V2Protocol.opSubscribe, const [], [
      evtPairStatus(uidD, 0),
    ], _uidBytes(uidD));
    final cfgBefore = radioConfigCount(fake);
    await provider.selectRemoteUID(uidD);
    await pumpUntil(
        fake, () async => provider.state == TrackerState.listening);
    expect(provider.isListenOnly, isFalse);
    expect(radioConfigCount(fake), cfgBefore + 1);   // the detach restore
    // the pair went out with the CH1 preset (the firmware sweep found
    // CH1 free) and the PAIR_STATUS ACKED completed the flow
    final subs = fake.sentFrames
        .where((f) => (f[8] & 0xFF) == V2Protocol.opSubscribe)
        .toList();
    expect(subs.last.sublist(9, 14), [..._uidBytes(uidD), 0x01]);
    provider.dispose();
  });

  test('reconnect re-runs the listen-only flow for the foreign tracker',
    () async {
  final fake = makeFake(caps: 0x1B);
  final provider = await connectProvider(fake);
  fake.onCommand(V2Protocol.opDiscover, const [],
      [evtDiscovered(uidB), evtDiscoveryDone(1)]);
  await provider.startScan();
  await pumpUntil(
      fake, () async => provider.discoveredDevices.containsKey(uidB));
  fake.onCommand(V2Protocol.opSubscribe, const [], [
    evtChannelHit(7, uidForeign),
    evtChannelHit(2, uidB),
    evtPairStatus(uidB, 0),
  ], _uidBytes(uidB));
  await provider.selectRemoteUID(uidB);
  await pumpUntil(
      fake, () async => provider.state == TrackerState.listening);
  await provider.selectRemoteUID(uidForeign);
  await pumpUntil(
      fake, () async => provider.state == TrackerState.listening);
  // disconnect + reconnect: the listen-only flow must be re-run (no
  // AUTO_PAIR for the foreign tracker, ever)
  await provider.disconnect();
  final cfgBefore = radioConfigCount(fake);
  final subForeignBefore = fake.sentFrames
      .where((f) => (f[8] & 0xFF) == V2Protocol.opSubscribe)
      .where((f) => f.sublist(9, 13).toString() ==
          _uidBytes(uidForeign).toString())
      .length;
  await provider.connect();
  await pumpUntil(
      fake, () async => provider.state == TrackerState.listening);
  expect(provider.listenOnlyUid, uidForeign);
  expect(radioConfigCount(fake), greaterThan(cfgBefore));
  final subs = fake.sentFrames
      .where((f) => (f[8] & 0xFF) == V2Protocol.opSubscribe)
      .where((f) => f.sublist(9, 13).toString() ==
          _uidBytes(uidForeign).toString())
      .toList();
  expect(subs.length, greaterThan(subForeignBefore));
  expect(subs.last.sublist(13, 14), [0x00]); // flags=0 again, never AUTO_PAIR
  provider.dispose();
});

test('pair budget adapts to CAP_CHANNEL_AUDIT (§5.4)', () async {
  final oldFw = makeFake(caps: 0x0B);
  final oldProvider = await connectProvider(oldFw);
  expect(oldProvider.pairBudget, const Duration(milliseconds: 8000));
  oldProvider.dispose();
  final v21 = makeFake(caps: 0x1B);
  final newProvider = await connectProvider(v21);
  expect(newProvider.pairBudget, const Duration(milliseconds: 122800));
  newProvider.dispose();
});

test('pair watchdog gives up at the budget and unsubscribes the row',
    () async {
  final fake = makeFake(caps: 0x0B); // 8 s budget
  final provider = await connectProvider(fake)
    ..pairBudgetOverride = const Duration(milliseconds: 50);
  fake.onCommand(V2Protocol.opDiscover, const [],
      [evtDiscovered(uidB), evtDiscoveryDone(1)]);
  await provider.startScan();
  await pumpUntil(
      fake, () async => provider.discoveredDevices.containsKey(uidB));
  fake.onCommand(V2Protocol.opSubscribe, const [], const []); // no events
  await provider.selectRemoteUID(uidB);
  expect(provider.state, TrackerState.connecting);
  await pumpUntil(
      fake, () async => provider.state == TrackerState.idle);
  // §4.8 hygiene: the created-but-unpaired row is unsubscribed
  expect(unsubscribeCount(fake), 1);
  provider.dispose();
});

test('NO_CHANNEL (status 3) fails the pair, logs and unsubscribes',
    () async {
  final fake = makeFake(caps: 0x1B);
  final provider = await connectProvider(fake);
  fake.onCommand(V2Protocol.opDiscover, const [],
      [evtDiscovered(uidB), evtDiscoveryDone(1)]);
  await provider.startScan();
  await pumpUntil(
      fake, () async => provider.discoveredDevices.containsKey(uidB));
  // every channel busy: hits for CH1..CH2 then NO_CHANNEL (truncated set
  // is enough to drive the flow)
  fake.onCommand(V2Protocol.opSubscribe, const [], [
    evtChannelHit(1, uidForeign, rssi: 0xB8),
    evtChannelHit(2, '99998888', rssi: 0xC0),
    evtPairStatus(uidB, 3),
  ]);
  await provider.selectRemoteUID(uidB);
  await pumpUntil(
      fake, () async => provider.state == TrackerState.idle);
  expect(unsubscribeCount(fake), 1);
  // the audit hits recorded the busy channels with their truth
  expect(provider.discoveredDevices[uidForeign]!.channelName, 'CH1');
  expect(provider.discoveredDevices['99998888']!.channelName, 'CH2');
  provider.dispose();
});

test('unknown pair status degrades conservatively (never throws)',
    () async {
  final fake = makeFake(caps: 0x0B);
  final provider = await connectProvider(fake);
  fake.onCommand(V2Protocol.opDiscover, const [],
      [evtDiscovered(uidB), evtDiscoveryDone(1)]);
  await provider.startScan();
  await pumpUntil(
      fake, () async => provider.discoveredDevices.containsKey(uidB));
  fake.onCommand(V2Protocol.opSubscribe, const [],
      [evtPairStatus(uidB, 99)]);
  await provider.selectRemoteUID(uidB);
  await pumpUntil(
      fake, () async => provider.state == TrackerState.idle);
  provider.dispose();
});

test('old firmware keeps the CR-1 settings-derived channel label',
    () async {
  final fake = makeFake(caps: 0x0B); // no cap 4 → fallback path
  final provider = await connectProvider(fake);
  fake.onCommand(V2Protocol.opDiscover, const [],
      [evtDiscovered(uidB), evtDiscoveryDone(1)]);
  await provider.startScan();
  await pumpUntil(
      fake, () async => provider.discoveredDevices.containsKey(uidB));
  fake.onCommand(V2Protocol.opSubscribe, const [],
      [evtPairStatus(uidB, 0)]);
  await provider.selectRemoteUID(uidB);
  await pumpUntil(
      fake, () async => provider.state == TrackerState.listening);
  // the connect defaults (434000000) are on the CH0 preset grid
  expect(provider.discoveredDevices[uidB]!.channelName, 'CH0');
  provider.dispose();
});

test('v2.1 pair ack without a hit keeps the honest CH— label', () async {
  final fake = makeFake(caps: 0x1B);
  final provider = await connectProvider(fake);
  fake.onCommand(V2Protocol.opDiscover, const [],
      [evtDiscovered(uidB), evtDiscoveryDone(1)]);
  await provider.startScan();
  await pumpUntil(
      fake, () async => provider.discoveredDevices.containsKey(uidB));
  fake.onCommand(V2Protocol.opSubscribe, const [],
      [evtPairStatus(uidB, 0)]); // chosen-channel hit lost/evicted
  await provider.selectRemoteUID(uidB);
  await pumpUntil(
      fake, () async => provider.state == TrackerState.listening);
  expect(provider.discoveredDevices[uidB]!.channelName, isNull);
  expect(provider.discoveredDevices[uidB]!.channelLabel, 'CH—');
  provider.dispose();
});

test('pair TIMEOUT self-heals: the recovery sweep finds the lost pair and '
    'attaches listen-only', () async {
  final fake = makeFake(caps: 0x1B);
  final provider = await connectProvider(fake);
  fake.onCommand(V2Protocol.opDiscover, const [],
      [evtDiscovered(uidB), evtDiscoveryDone(1)]);
  await provider.startScan();
  await pumpUntil(
      fake, () async => provider.discoveredDevices.containsKey(uidB));
  // the AUTO_PAIR handshake times out (the tracker's PAIR_ACK was lost —
  // the tracker committed on PAIR_CMD receipt and is now paired on CH2)
  fake.onCommand(V2Protocol.opSubscribe, const [],
      [evtPairStatus(uidB, 1)], [..._uidBytes(uidB), 0x01]);
  // the recovery sweep hears the tracker transmitting on its channel
  fake.onCommand(V2Protocol.opChannelAudit, const [], [
    evtChannelHit(2, uidB),
    evtChannelAuditDone(3),
  ]);
  // the listen-only attach subscribes flags=0 (never a second AUTO_PAIR
  // — a paired tracker no longer listens on the discovery channel)
  fake.onCommand(V2Protocol.opSubscribe, const [], const [],
      [..._uidBytes(uidB), 0x00]);
  await provider.selectRemoteUID(uidB);
  await pumpUntil(
      fake, () async => provider.state == TrackerState.listening);
  expect(provider.listenOnlyUid, uidB);
  expect(provider.discoveredDevices[uidB]!.channelLabel, 'CH2');
  // our own recovered pair, not a foreign one
  expect(provider.discoveredDevices[uidB]!.pairedElsewhere, isFalse);
  // tuned to the CH2 preset (434.4 MHz, SF10/BW125)
  final cfg = fake.sentFrames
      .where((f) => (f[8] & 0xFF) == V2Protocol.opRadioConfig)
      .last;
  expect(cfg.sublist(9, 15), [...le32(434400000), 10, 4]);
  final subs = fake.sentFrames
      .where((f) => (f[8] & 0xFF) == V2Protocol.opSubscribe)
      .toList();
  expect(subs.last.sublist(9, 14), [..._uidBytes(uidB), 0x00]);
  provider.dispose();
});

test('lost-pair recovery gives up cleanly when the sweep hears nothing',
    () async {
  final fake = makeFake(caps: 0x1B);
  final provider = await connectProvider(fake);
  fake.onCommand(V2Protocol.opDiscover, const [],
      [evtDiscovered(uidB), evtDiscoveryDone(1)]);
  await provider.startScan();
  await pumpUntil(
      fake, () async => provider.discoveredDevices.containsKey(uidB));
  fake.onCommand(V2Protocol.opSubscribe, const [],
      [evtPairStatus(uidB, 1)], [..._uidBytes(uidB), 0x01]);
  fake.onCommand(V2Protocol.opChannelAudit, const [],
      [evtChannelAuditDone(5)]); // no decodable tracker anywhere
  final cfgAtScan = radioConfigCount(fake); // the scan's discovery restore
  await provider.selectRemoteUID(uidB);
  await pumpUntil(
      fake,
      () async => fake.sentFrames
          .any((f) => (f[8] & 0xFF) == V2Protocol.opChannelAudit));
  // let the sweep's AUDIT_DONE land and the give-up run
  await Future<void>.delayed(const Duration(milliseconds: 50));
  // no tune, no attach: the row stays for the normal flows
  expect(provider.listenOnlyUid, isNull);
  expect(radioConfigCount(fake), cfgAtScan);
  expect(provider.state, TrackerState.idle);
  provider.dispose();
});

test('Start Scan re-tunes the discovery radio before the first INQ',
    () async {
  // A force-stopped app leaves the device radio on a foreign channel
  // (e.g. a listen-only tune) with no session knowledge; DISCOVER
  // broadcasts on the CURRENT radio config, so the scan must restore the
  // discovery channel (f/s/b from the settings table) first.
  final fake = makeFake(caps: 0x1B);
  final provider = await connectProvider(fake);
  fake.onCommand(V2Protocol.opDiscover, const [],
      [evtDiscoveryDone(0)]);
  await provider.startScan();
  await pumpUntil(
      fake, () async => fake.sentFrames
          .any((f) => (f[8] & 0xFF) == V2Protocol.opDiscover));
  final cfg = fake.sentFrames
      .where((f) => (f[8] & 0xFF) == V2Protocol.opRadioConfig)
      .toList();
  expect(cfg, isNotEmpty);
  // discovery channel from the settings table: f=434000000, s=9, b=4
  expect(cfg.last.sublist(9, 15),
      [...le32(434000000), 9, 4]);
  // the INQ only goes out AFTER the radio is back on channel
  final cfgIdx = fake.sentFrames.indexOf(cfg.last);
  final discIdx = fake.sentFrames
      .indexWhere((f) => (f[8] & 0xFF) == V2Protocol.opDiscover);
  expect(cfgIdx, lessThan(discIdx));
  provider.dispose();
});test('scan interleaves a CHANNEL_AUDIT sweep that finds paired trackers',
    () async {
  // v2.1 firmware (caps bit 4): the continuous scan alternates INQ
  // windows with CHANNEL_AUDIT sweeps — the audit finds PAIRED
  // trackers sitting on their preset channels (the original
  // channel-scan behaviour, restored).
  const uidC = '11223344';
  final fake = makeFake(caps: 0x1B);
  final provider = await connectProvider(fake);
  fake.onCommand(V2Protocol.opDiscover, const [], [
    evtDiscoveryDone(0),   // nothing on the discovery channel
  ]);
  fake.onCommand(V2Protocol.opChannelAudit, const [], [
    evtChannelHit(7, uidC),                       // a PAIRED tracker on CH7
    evtChannelAuditDone(1),
  ]);

  await provider.startScan();
  await pumpUntil(fake,
      () async => provider.discoveredDevices.containsKey(uidC));
  // the sweep ran and its hit became a row WITH its channel
  expect(provider.discoveredDevices[uidC]!.channelLabel, 'CH7');
  expect(provider.discoveredDevices[uidC]!.pairedElsewhere, isTrue);
  expect(provider.state, TrackerState.scanning);   // the cycle continues
  final ops = fake.sentFrames.map((f) => f[8] & 0xFF).toList();
  expect(ops, contains(V2Protocol.opChannelAudit));
  // dwell=1000 stop_on_free=0: the 500 ms window has a blind band against
  // the GPS-locked 1 Hz telemetry grid (a mid-burst visit reads the
  // channel FREE) — measured 2/4 catches at 500 ms, 3/3 at 1000 ms.
  final audit = fake.sentFrames
      .where((f) => (f[8] & 0xFF) == V2Protocol.opChannelAudit)
      .first;
  expect(audit.sublist(9, 12), [0xE8, 0x03, 0x00]);
  // the audit DONE re-arms the discovery window (the cycle continues)
  expect(ops, contains(V2Protocol.opDiscover));
  provider.dispose();
});

test('clear devices detaches tracking: idle + unsubscribe + radio restore',
    () async {
  // v2.1 firmware: caps bit 4 + the chosen-channel EVT_CHANNEL_HIT the
  // real device streams just before PAIR_STATUS
  final fake = makeFake(caps: 0x1B);
  final provider = await connectProvider(fake);
  fake.onCommand(V2Protocol.opDiscover, const [], [
    evtDiscovered(uidB),
    evtDiscoveryDone(1),
  ]);
  await provider.startScan();
  await pumpUntil(fake, () async => provider.discoveredDevices.containsKey(uidB));
  fake.onCommand(V2Protocol.opSubscribe, const [],
      [evtChannelHit(1, uidB), evtPairStatus(uidB, 0)]);
  await provider.selectRemoteUID(uidB);
  await pumpUntil(fake, () async => provider.state == TrackerState.listening);
  expect(provider.discoveredDevices[uidB]!.channelLabel, 'CH1');

  provider.clearDiscoveredDevices();
  await pumpUntil(fake, () async => provider.state == TrackerState.idle);
  expect(provider.state, TrackerState.idle);
  expect(provider.selectedRemoteUID, isNull);
  expect(provider.discoveredDevices, isEmpty);

  // the device-side row is dropped AND the radio goes back to the
  // discovery channel — otherwise the next scan broadcasts on CH1 where
  // unpaired trackers never listen
  final ops = fake.sentFrames.map((f) => f[8] & 0xFF).toList();
  expect(ops, contains(V2Protocol.opUnsubscribe));
  expect(ops, contains(V2Protocol.opRadioConfig));
  provider.dispose();
});

}
