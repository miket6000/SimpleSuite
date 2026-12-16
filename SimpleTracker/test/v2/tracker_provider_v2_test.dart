import 'package:flutter_test/flutter_test.dart';
import 'package:gps_tracker/logic/v2/v2_protocol.dart';
import 'package:gps_tracker/models/app_state.dart';
import 'package:gps_tracker/providers/tracker_provider.dart';

import 'fake_v2_device.dart';

/// Phase 6.3 provider flows against a scripted v2 device (async events).
/// Port of the Java TrackerProviderV2Test (7 scenarios).
const uidB = 'ecceb7e8';

FakeV2Device makeFake({int infoVbat = 0}) {
  final fake = FakeV2Device();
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
  // SETTINGS_GET one-shot table: [n=1]['b'][value u32 = 4]
  fake.onCommand(
      V2Protocol.opSettingsGet, [1, 0x62, 4, 0, 0, 0], const []);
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
    while (provider.state != TrackerState.tracking) {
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
    expect(provider.state, TrackerState.pairing);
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
    while (provider.state != TrackerState.tracking) {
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

  test('telemetry from unselected uid does not render', () async {    final fake = makeFake();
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
}
