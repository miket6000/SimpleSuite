import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gps_tracker/models/app_state.dart';
import 'package:gps_tracker/providers/tracker_provider.dart';

/// Phase 5 bench harness (PORT_PLAN G5): drives the REAL desktop stack
/// (PlatformSerialTransport → V2Session → GroundStationService →
/// TrackerProvider) against a real V2 unit over USB CDC.
///
/// Skipped unless the bench environment is set:
///   SIMPLETRACKER_BENCH=1
///   SIMPLETRACKER_PORT=/dev/serial/by-id/usb-... (the unit to drive)
///
/// Run from SimpleTracker/:
///   LD_LIBRARY_PATH=build/linux/x64/debug/bundle/lib \
///   SIMPLETRACKER_BENCH=1 SIMPLETRACKER_PORT=`<port>` \
///   flutter test test/bench_v2_test.dart
///
/// Prerequisites: a second unit on the bench answers DISCOVER on the
/// discovery channel (both units boot ground-station mode; SUBSCRIBE
/// AUTO_PAIR switches the remote to tracker mode).
Future<void> pumpUntil(bool Function() cond,
    {required String what, Duration timeout = const Duration(seconds: 15)}) async {
  final deadline = DateTime.now().add(timeout);
  while (!cond()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('bench: condition not met within ${timeout.inSeconds}s: $what');
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

void main() {
  final enabled =
      Platform.environment['SIMPLETRACKER_BENCH'] == '1';
  final port = Platform.environment['SIMPLETRACKER_PORT'];

  test('bench: full V2 ground-station session on real hardware', () async {
    final provider = TrackerProvider(); // real PlatformSerialTransport
    addTearDown(provider.dispose);

    final log = <String>[];
    void bench(String line) => log.add(line);

    // 1. connect (§5.4: HELLO → caps → INFO → SUBS_READ → uid=0
    //    LOCAL_FIX_STREAM → SETTINGS_GET)
    provider.selectPort(port!);
    await provider.connect();
    await pumpUntil(() => provider.state == TrackerState.idle,
        what: 'connect to IDLE', timeout: const Duration(seconds: 15));
    bench('connected: gsUid=${provider.groundStationUid} '
        'caps=0x${provider.caps.toRadixString(16)}');
    expect(provider.caps & 0x0B, 0x0B,
        reason: 'reference firmware answers caps bits 0,1,3');

    // 2. discovery window — the second bench unit answers
    await provider.startScan();
    await pumpUntil(() => provider.discoveredDevices.isNotEmpty,
        what: 'DISCOVER finds the second unit',
        timeout: const Duration(seconds: 12));
    final remoteUid = provider.discoveredDevices.keys.first;
    bench('discovered: $remoteUid '
        '(rssi ${provider.discoveredDevices[remoteUid]!.rssi})');

    // 3. SUBSCRIBE AUTO_PAIR → PAIR_STATUS ACKED → TRACKING
    await provider.selectRemoteUID(remoteUid);
    await pumpUntil(() => provider.state == TrackerState.tracking,
        what: 'pair completes to TRACKING',
        timeout: const Duration(seconds: 12));
    bench('tracking: $remoteUid');
    expect(provider.discoveredDevices[remoteUid]!.isPaired, isTrue);

    // 4. telemetry stream (~2 s cadence; the bench unit streams real fixes)
    await pumpUntil(() => provider.telemetry?.remoteFix != null,
        what: 'first remote fix from EVT_TELEMETRY',
        timeout: const Duration(seconds: 30));
    final fix = provider.telemetry!.remoteFix!;
    bench('telemetry: lat=${fix.latitude?.toStringAsFixed(5)} '
        'lon=${fix.longitude?.toStringAsFixed(5)} '
        'alt=${fix.altitude} sats=${fix.numSatellites} '
        'rssi=${provider.telemetry!.rssi}');

    // 5. local fix stream (GAP L: uid=0 pseudo-row, caps bit 3)
    await pumpUntil(() => provider.telemetry?.localFix?.hasFix == true,
        what: 'EVT_LOCAL_FIX with a valid fix',
        timeout: const Duration(seconds: 30));
    bench('local fix: '
        'lat=${provider.telemetry!.localFix!.latitude?.toStringAsFixed(5)}');

    // 6. derived telemetry over a real link
    await pumpUntil(
        () => provider.telemetry?.distance != null,
        what: 'distance/bearing/elevation derived from both fixes',
        timeout: const Duration(seconds: 10));
    bench('derived: distance=${provider.telemetry!.distance!.toStringAsFixed(1)} m '
        'bearing=${provider.telemetry!.bearing!.toStringAsFixed(1)}° '
        'elevation=${provider.telemetry!.elevation!.toStringAsFixed(1)}°');

    // 7. voltage round trip (30 s timer + on-demand request)
    await provider.requestVoltage(remoteUid);
    await pumpUntil(
        () => provider.logs
            .any((l) => l.contains('Battery $remoteUid:')),
        what: 'EVT_VOLTAGE logged',
        timeout: const Duration(seconds: 12));
    bench('voltage: ${provider.logs.lastWhere((l) => l.contains('Battery'))}');

    // 8. settings: the connect path already ran SETTINGS_GET; verify rows
    final freq = provider.settings['f']!.value;
    bench('settings loaded: f=$freq b=${provider.settings['b']!.value} '
        's=${provider.settings['s']!.value}');
    expect(provider.settings, contains('f'));

    // 9. steady-state soak: telemetry keeps updating (10 s)
    final first = provider.telemetry!.remoteFix!.timestamp;
    await Future<void>.delayed(const Duration(seconds: 10));
    final second = provider.telemetry!.remoteFix!.timestamp;
    bench('soak: fix updated=${second != null && second != first}');
    expect(second, isNot(first), reason: 'telemetry must keep streaming');

    // 10. disconnect cleanly
    await provider.disconnect();
    expect(provider.state, TrackerState.disconnected);
    bench('disconnected cleanly');

    stdout.writeln('==== BENCH TRANSCRIPT ====');
    for (final line in log) {
      stdout.writeln(line);
    }
    for (final line in provider.logs) {
      stdout.writeln('log> $line');
    }
  },
      timeout: const Timeout(Duration(minutes: 4)),
      skip: !enabled
          ? 'bench requires SIMPLETRACKER_BENCH=1 (and attached hardware)'
          : false);
}
