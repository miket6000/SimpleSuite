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
    {required String what,
    Duration timeout = const Duration(seconds: 15),
    void Function()? onFail}) async {
  final deadline = DateTime.now().add(timeout);
  while (!cond()) {
    if (DateTime.now().isAfter(deadline)) {
      onFail?.call();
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
    // Clean slate: a completed pair leaves the GS paired and the remote
    // in tracker mode (volatile settings persist until power cycle), so
    // every run must start from a power cycle. SIMPLETRACKER_HUB selects
    // the switched-hub location (uhubctl -l) whose ports 1,2 hold the two
    // units; both are cycled with --force.
    final hub = Platform.environment['SIMPLETRACKER_HUB'];
    if (hub != null) {
      final r = await Process.run('~/.local/bin/uhubctl'.replaceFirst('~', Platform.environment['HOME'] ?? ''),
          ['-l', hub, '-p', '1,2', '--force', '-a', 'cycle']);
      stdout.writeln('uhubctl: ${r.stdout.toString().trim().split('\n').last}');
      // wait for re-enumeration of the target port
      final deadline = DateTime.now().add(const Duration(seconds: 15));
      while (DateTime.now().isBefore(deadline)) {
        final f = File(port!);
        if (await f.exists()) break;
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
      await Future<void>.delayed(const Duration(seconds: 3));
    }

    final provider = TrackerProvider(); // real PlatformSerialTransport
    addTearDown(provider.dispose);

    final log = <String>[];
    void bench(String line) {
      log.add(line);
      stdout.writeln('bench> $line');
    }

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

    // 3. SUBSCRIBE AUTO_PAIR → PAIR_STATUS ACKED → TRACKING. The pair
    // ACK is an immediate over-air reply (known-lossy ~20-40%), so retry
    // the subscribe when the flow doesn't complete.
    for (var attempt = 1; attempt <= 4; attempt++) {
      await provider.selectRemoteUID(remoteUid);
      final deadline = DateTime.now().add(const Duration(seconds: 9));
      while (DateTime.now().isBefore(deadline)) {
        if (provider.state == TrackerState.tracking) break;
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      if (provider.state == TrackerState.tracking) break;
      bench('pair attempt $attempt did not complete (state '
          '${provider.state}) — unsubscribing and retrying');
      for (final l in provider.logs) {
        if (l.contains('PAIR') ||
            l.contains('EVT') ||
            l.contains('STATE') ||
            l.contains('RSP_ERR') ||
            l.contains('SUBSCRIBE')) {
          stdout.writeln('log> $l');
        }
      }
      await provider.selectRemoteUID(null); // unsubscribe the device-side row
    }
    await pumpUntil(() => provider.state == TrackerState.tracking,
        what: 'pair completes to TRACKING',
        timeout: const Duration(seconds: 5));
    bench('tracking: $remoteUid');
    expect(provider.discoveredDevices[remoteUid]!.isPaired, isTrue);

    // 4. telemetry stream (~2 s cadence). EVT_TELEMETRY arrives
    // regardless of fix quality (the tracker transmits every ~2 s); a GPS
    // fix on B depends on sky view and is observed but not required.
    await pumpUntil(() => provider.telemetry != null,
        what: 'first EVT_TELEMETRY rendered', timeout: const Duration(seconds: 30));
    final firstTelemetry = provider.telemetry;
    bench('telemetry streaming: rssi=${firstTelemetry!.rssi} '
        'remoteFix=${firstTelemetry.remoteFix != null ? 'yes' : 'no fix yet'}');

    // observe the remote fix if/when B acquires one (up to 45 s of sky view)
    DateTime? fixDeadline =
        DateTime.now().add(const Duration(seconds: 45));
    while (DateTime.now().isBefore(fixDeadline)) {
      final fix = provider.telemetry?.remoteFix;
      if (fix != null) {
        bench('telemetry: lat=${fix.latitude?.toStringAsFixed(5)} '
            'lon=${fix.longitude?.toStringAsFixed(5)} '
            'alt=${fix.altitude} sats=${fix.numSatellites} '
            'rssi=${provider.telemetry!.rssi}');
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    if (provider.telemetry?.remoteFix == null) {
      bench('remote fix: none within 45 s (B still acquiring GPS — '
          'not a protocol failure)');
    }

    // 5. local fix stream (GAP L: uid=0 pseudo-row, caps bit 3). The
    // RENDER of EVT_LOCAL_FIX is the protocol gate; a valid GPS fix
    // depends on sky view (A just power-cycled) and is observed.
    await pumpUntil(() => provider.telemetry?.localFix != null,
        what: 'EVT_LOCAL_FIX rendered (GAP L lone-local-fix surface)',
        timeout: const Duration(seconds: 30));
    final fixDeadline2 = DateTime.now().add(const Duration(seconds: 90));
    while (DateTime.now().isBefore(fixDeadline2)) {
      final lf = provider.telemetry?.localFix;
      if (lf?.hasFix == true) {
        bench('local fix: '
            'lat=${lf!.latitude?.toStringAsFixed(5)} '
            'lon=${lf.longitude?.toStringAsFixed(5)} '
            'alt=${lf.altitude} sats=${lf.numSatellites}');
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    if (provider.telemetry?.localFix?.hasFix != true) {
      bench('local fix: EVT_LOCAL_FIX renders but no valid fix within '
          '90 s (A still acquiring GPS — not a protocol failure)');
    }

    // 6. derived telemetry over a real link (only meaningful with both fixes)
    if (provider.telemetry?.remoteFix != null &&
        provider.telemetry?.localFix != null) {
      await pumpUntil(
          () => provider.telemetry?.distance != null,
          what: 'distance/bearing/elevation derived from both fixes',
          timeout: const Duration(seconds: 10));
      bench('derived: '
          'distance=${provider.telemetry!.distance!.toStringAsFixed(1)} m '
          'bearing=${provider.telemetry!.bearing!.toStringAsFixed(1)}° '
          'elevation=${provider.telemetry!.elevation!.toStringAsFixed(1)}°');
    } else {
      bench('derived: skipped (no remote fix — tiles render once B '
          'acquires GPS)');
    }

    // 7. voltage round trip (30 s timer + on-demand request). The
    // tracker's immediate over-air replies are known-lossy (documented
    // ~20-40% in some runs), so retry — one silent attempt is normal.
    var voltageLogged = false;
    for (var attempt = 1; attempt <= 6 && !voltageLogged; attempt++) {
      await provider.requestVoltage(remoteUid);
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (DateTime.now().isBefore(deadline)) {
        if (provider.logs.any((l) => l.contains('Battery $remoteUid:'))) {
          voltageLogged = true;
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
      if (!voltageLogged) {
        bench('voltage attempt $attempt: no reply yet (immediate-reply '
            'lossiness) — retrying');
      }
    }
    expect(voltageLogged, isTrue,
        reason: 'EVT_VOLTAGE must land within 6 attempts');
    bench('voltage: '
        '${provider.logs.lastWhere((l) => l.contains('Battery'))}');

    // 8. settings: the connect path already ran SETTINGS_GET; verify rows
    final freq = provider.settings['f']!.value;
    bench('settings loaded: f=$freq b=${provider.settings['b']!.value} '
        's=${provider.settings['s']!.value}');
    expect(provider.settings, contains('f'));

    // 9. steady-state soak: telemetry keeps updating (10 s) — a fresh
    // TelemetryModel instance is rendered per EVT_TELEMETRY, so identity
    // churn proves the stream (fix content depends on GPS).
    var last = provider.telemetry;
    var updated = false;
    final soakDeadline = DateTime.now().add(const Duration(seconds: 10));
    while (DateTime.now().isBefore(soakDeadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
      final current = provider.telemetry;
      if (!identical(current, last)) {
        last = current;
        updated = true;
      }
    }
    bench("soak: telemetry stream updated=$updated");
    expect(updated, isTrue, reason: 'telemetry must keep streaming');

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
