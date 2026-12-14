import 'package:flutter_test/flutter_test.dart';
import 'package:gps_tracker/logic/v2/v2_protocol.dart';
import 'package:gps_tracker/services/logging_service.dart';
import 'package:gps_tracker/services/ground_station_service.dart';
import 'package:gps_tracker/services/settings_service.dart';

import 'fake_v2_device.dart';

/// §4.13/§4.14 settings load + upload against the scripted device.
/// Port of the Java SettingsServiceV2Test.
List<int> table(List<Object> kv) {
  // [n]['label'][value u32 LE] rows
  final out = List<int>.filled(1 + (kv.length ~/ 2) * 5, 0);
  out[0] = kv.length ~/ 2;
  var o = 1;
  for (var i = 0; i < kv.length; i += 2) {
    out[o] = (kv[i] as String).codeUnitAt(0);
    final v = kv[i + 1] as int;
    out[o + 1] = v & 0xFF;
    out[o + 2] = (v >> 8) & 0xFF;
    out[o + 3] = (v >> 16) & 0xFF;
    out[o + 4] = (v >> 24) & 0xFF;
    o += 5;
  }
  return out;
}

final class Rig {
  final FakeV2Device fake;
  final GroundStationService gs;
  final LoggingService log;
  const Rig(this.fake, this.gs, this.log);
}

Future<Rig> rig() async {
  final fake = FakeV2Device();
  fake.uid = 'd0f85e68';
  fake.onCommand(V2Protocol.opInfo, List.filled(16, 0), const []);
  fake.onCommand(V2Protocol.opSubsRead, [0], const []);
  final log = LoggingService();
  final gs = GroundStationService(fake, log);
  gs.wireTransportEvents();
  expect(await gs.connect('/dev/fake0'), isNotNull);
  return Rig(fake, gs, log);
}

void main() {
  test('load maps device table into settings', () async {
    final r = await rig();
    r.fake.onCommand(V2Protocol.opSettingsGet, table(['b', 3, 's', 10]), const []);
    final svc = V2SettingsService(r.gs, r.log);
    await svc.loadFromDevice();
    expect(svc.settings['b']!.value, 3);
    expect(svc.settings['s']!.value, 10);
    // untouched defaults stay
    expect(svc.settings['c']!.value, 1);
  });

  test('load empty table keeps defaults', () async {
    final r = await rig();
    r.fake.onCommand(V2Protocol.opSettingsGet, [0], const []);
    final svc = V2SettingsService(r.gs, r.log);
    await svc.loadFromDevice();
    // defaults preserved
    expect(svc.settings['b']!.value, 4);
  });

  test('upload sends SETTINGS_SET only for modified', () async {
    final r = await rig();
    r.fake.onCommand(V2Protocol.opSettingsGet, table(['b', 3]), const []);
    r.fake.onCommand(V2Protocol.opSettingsSet, const [], const []);
    final svc = V2SettingsService(r.gs, r.log);
    await svc.loadFromDevice();
    // modify two settings → both uploaded
    svc.settings['b']!.value = 4;
    svc.settings['s']!.value = 7;
    expect(await svc.uploadToDevice(), isTrue);
    final setCmds = r.fake.sentFrames
        .where((f) => (f[8] & 0xFF) == V2Protocol.opSettingsSet)
        .length;
    expect(setCmds, 2);
    // args: [label][value u32 LE] after the opcode byte — select 'b' by label
    final first = r.fake.sentFrames.firstWhere((f) =>
        (f[8] & 0xFF) == V2Protocol.opSettingsSet && (f[9] & 0xFF) == 0x62);
    expect(first[9] & 0xFF, 0x62);
    expect(
      (first[10] & 0xFF) |
          ((first[11] & 0xFF) << 8) |
          ((first[12] & 0xFF) << 16) |
          ((first[13] & 0xFF) << 24),
      4,
    );
  });

  test('silent SETTINGS_GET keeps defaults and logs the failure', () async {
    final r = await rig();
    r.fake.silence(V2Protocol.opSettingsGet); // → session.send times out
    final svc = V2SettingsService(r.gs, r.log);
    await svc.loadFromDevice();
    expect(svc.settings['b']!.value, 4);
    expect(svc.settings['b']!.modified, isFalse);
    // the failure was logged
    expect(r.log.log.any((l) => l.contains('SETTINGS_GET failed')), isTrue);
  }, timeout: const Timeout(Duration(seconds: 10)));

  test('empty SETTINGS_GET table is not a failure', () async {
    final r = await rig();
    r.fake.onCommand(V2Protocol.opSettingsGet, const [], const []);
    final svc = V2SettingsService(r.gs, r.log);
    await svc.loadFromDevice();
    // Java: null ⇒ failure log; empty map ⇒ "table empty" log
    expect(r.log.log.any((l) => l.contains('Device settings table empty')),
        isTrue);
    expect(r.log.log.any((l) => l.contains('SETTINGS_GET failed')), isFalse);
  });
}
