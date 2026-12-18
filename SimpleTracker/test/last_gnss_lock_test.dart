import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gps_tracker/models/gps_fix.dart';
import 'package:gps_tracker/widgets/live_map_widget.dart';
import 'package:gps_tracker/widgets/map/last_gnss_lock_store.dart';
import 'package:latlong2/latlong.dart';

import 'map_test_helpers.dart';

/// The map's no-live-fix fallback: centre on the last recorded GNSS lock
/// (persisted across runs), or the NZRA launch field when there is no
/// record at all.

LastGnssLockStore _tempStore(Directory dir, [String name = 'l.properties']) =>
    LastGnssLockStore(
        fileFactory: () async => File('${dir.path}/$name'));

GpsFix _fix({bool? hasFix, double? lat, double? lon}) => GpsFix(
    hasFix: hasFix,
    timestamp: null,
    latitude: lat,
    longitude: lon,
    altitude: null,
    numSatellites: null);

Future<void> _pumpMap(WidgetTester tester,
    {({double latitude, double longitude})? lastGnssLock}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: LiveMapWidget(
          latitude: null, // no live fix at all
          longitude: null,
          tileProviderOverride: SolidTileProvider(),
          lastGnssLock: lastGnssLock,
        ),
      ),
    ),
  );
  await settleMap(tester);
}

void main() {
  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
  });

  test('lockPositionFrom: remote lock wins over local', () {
    final pos = lockPositionFrom(
      _fix(hasFix: true, lat: -37.0, lon: 175.0),
      _fix(hasFix: true, lat: -36.0, lon: 174.0),
    );
    expect(pos, (latitude: -37.0, longitude: 175.0));
  });

  test('lockPositionFrom: local lock used when remote has none', () {
    final pos = lockPositionFrom(
      _fix(hasFix: false, lat: null, lon: null),
      _fix(hasFix: true, lat: -36.5, lon: 174.5),
    );
    expect(pos, (latitude: -36.5, longitude: 174.5));
  });

  test('lockPositionFrom: no lock / unpositioned lock -> null', () {
    expect(lockPositionFrom(null, null), isNull);
    expect(lockPositionFrom(_fix(hasFix: false), _fix(hasFix: false)), isNull);
    // hasFix but no position (fix quality 1 without coordinates, say)
    expect(
        lockPositionFrom(_fix(hasFix: true, lat: null, lon: null), null),
        isNull);
  });

  test('store: save/load round-trip', () async {
    final dir = await Directory.systemTemp.createTemp('gnsslock');
    addTearDown(() => dir.delete(recursive: true));
    final store = _tempStore(dir);

    expect(await store.load(), isNull); // no record yet
    await store.save(-37.5553827, 175.2427935);
    expect(
        await store.load(), (latitude: -37.5553827, longitude: 175.2427935));
  });

  test('store: malformed file treated as no record', () async {
    final dir = await Directory.systemTemp.createTemp('gnsslock');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/l.properties');
    await file.writeAsString('# comment only, no data\nfoo=bar\n');
    expect(await _tempStore(dir).load(), isNull);
    await file.writeAsString('lat=not-a-number\nlon=1\n');
    expect(await _tempStore(dir).load(), isNull);
  });

  testWidgets('no live fix, no record: map centres on the NZRA field',
      (tester) async {
    _settleView(tester);
    await _pumpMap(tester);

    final map = tester.widget<FlutterMap>(find.byType(FlutterMap));
    expect(
        map.options.initialCenter,
        LatLng(nzraLaunchField.latitude, nzraLaunchField.longitude));
    expect(find.byType(FlutterMap), findsOneWidget);
    expect(find.textContaining('NZ Rocketry Association field'),
        findsOneWidget);
  });

  testWidgets('no live fix, record exists: map centres on the last lock',
      (tester) async {
    _settleView(tester);
    await _pumpMap(
      tester,
      lastGnssLock: (latitude: -37.5553827, longitude: 175.2427935),
    );

    final map = tester.widget<FlutterMap>(find.byType(FlutterMap));
    expect(map.options.initialCenter, const LatLng(-37.5553827, 175.2427935));
    expect(find.textContaining('last GNSS lock'), findsOneWidget);
  });

  testWidgets('live fix present: map centres on the fix, no notice',
      (tester) async {
    _settleView(tester);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LiveMapWidget(
            latitude: -36.0,
            longitude: 174.0,
            tileProviderOverride: SolidTileProvider(),
            lastGnssLock: (latitude: -37.0, longitude: 175.0),
          ),
        ),
      ),
    );
    await settleMap(tester);

    final map = tester.widget<FlutterMap>(find.byType(FlutterMap));
    expect(map.options.initialCenter, const LatLng(-36.0, 174.0));
    expect(find.textContaining('last GNSS lock'), findsNothing);
    expect(find.textContaining('NZ Rocketry Association field'), findsNothing);
  });
}

void _settleView(WidgetTester tester) {
  tester.view.physicalSize = const Size(800, 600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
}
