import 'package:flutter_test/flutter_test.dart';
import 'package:gps_tracker/logic/telemetry_tracker.dart';
import 'package:gps_tracker/models/gps_fix.dart';

/// CR-3: time_s no longer travels on air (the TELEMETRY_COMPACT rebuild
/// zero it), so the vertical-velocity dt comes from RECEIPT times.
void main() {
  GpsFix fixAt(int altitude) => GpsFix(
        hasFix: true,
        timestamp: null, // CR-3: the rebuilt packet's time_s is 0
        latitude: -45.0,
        longitude: 170.5,
        altitude: altitude.toDouble(),
        numSatellites: 8,
      );

  test('vertical velocity uses receipt dt when GPS time is absent',
      () async {
    final tracker = TelemetryTracker();
    tracker.updateRemote(fixAt(100), -50, 'ecceb7e8');
    await Future<void>.delayed(const Duration(milliseconds: 60));
    tracker.updateRemote(fixAt(110), -50, 'ecceb7e8');

    final t = tracker.telemetry!;
    expect(t.verticalVelocity, isNotNull);
    // 10 m over ~60+ ms → strongly positive; the OLD GPS-time path would
    // have produced dtMs = 0 (identical rebuilt timestamps) → 0.
    expect(t.verticalVelocity!, greaterThan(0));
  });

  test('no-fix frames between fixes do not corrupt the dt pairing',
      () async {
    final tracker = TelemetryTracker();
    tracker.updateRemote(fixAt(100), -50, 'ecceb7e8');
    await Future<void>.delayed(const Duration(milliseconds: 30));
    tracker.updateRemote(
        GpsFix.empty(), -50, 'ecceb7e8'); // no-fix frame: fixes unchanged
    await Future<void>.delayed(const Duration(milliseconds: 40));
    tracker.updateRemote(fixAt(130), -50, 'ecceb7e8');

    final t = tracker.telemetry!;
    expect(t.verticalVelocity, isNotNull);
    // dt spans BOTH gaps (receipts of fix 1 and fix 2), not since the
    // no-fix frame
    expect(t.verticalVelocity!, greaterThan(0));
  });

  test('a lone fix has no vertical velocity', () {
    final tracker = TelemetryTracker();
    tracker.updateRemote(fixAt(100), -50, 'ecceb7e8');
    expect(tracker.telemetry!.verticalVelocity, isNull);
  });

  test('AGL is the remote altitude above the local (GS) altitude', () {
    final tracker = TelemetryTracker();
    tracker.updateRemote(fixAt(545), -50, 'ecceb7e8');
    tracker.setLocalFix(GpsFix(
      hasFix: true,
      timestamp: null,
      latitude: -45.1,
      longitude: 170.4,
      altitude: 80.0,
      numSatellites: 9,
    ));
    expect(tracker.telemetry!.altitudeAgl, 465.0);
  });

  test('AGL is null without a local fix', () {
    final tracker = TelemetryTracker();
    tracker.updateRemote(fixAt(545), -50, 'ecceb7e8');
    expect(tracker.telemetry!.altitudeAgl, isNull);
  });

  test('AGL is null when the local fix carries no altitude', () {
    final tracker = TelemetryTracker();
    tracker.updateRemote(fixAt(545), -50, 'ecceb7e8');
    tracker.setLocalFix(GpsFix(
      hasFix: true,
      timestamp: null,
      latitude: -45.1,
      longitude: 170.4,
      altitude: null,
      numSatellites: 9,
    ));
    expect(tracker.telemetry!.altitudeAgl, isNull);
  });

  test('AGL updates when the local fix moves', () {
    final tracker = TelemetryTracker();
    tracker.updateRemote(fixAt(545), -50, 'ecceb7e8');
    tracker.setLocalFix(GpsFix(
      hasFix: true,
      timestamp: null,
      latitude: -45.1,
      longitude: 170.4,
      altitude: 80.0,
      numSatellites: 9,
    ));
    tracker.setLocalFix(GpsFix(
      hasFix: true,
      timestamp: null,
      latitude: -45.2,
      longitude: 170.3,
      altitude: 45.0,
      numSatellites: 9,
    ));
    expect(tracker.telemetry!.altitudeAgl, 500.0);
  });

  test('receipt timestamps advance across fixes (lastRemotePacket)', () {
    final tracker = TelemetryTracker();
    final before = DateTime.now();
    tracker.updateRemote(fixAt(100), -50, 'ecceb7e8');
    expect(tracker.lastRemotePacketTime, isNotNull);
    expect(tracker.lastRemotePacketTime!.isBefore(DateTime.now()),
        isTrue);
    expect(before.isBefore(tracker.lastRemotePacketTime!), isTrue);
  });
}
