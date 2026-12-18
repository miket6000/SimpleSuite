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
    LastGnssLockStore(fileFactory: () async => File('${dir.path}/$name'));

GpsFix _fix({bool? hasFix, double? lat, double? lon}) => GpsFix(
    hasFix: hasFix,
    timestamp: null,
    latitude: lat,
    longitude: lon,
    altitude: null,
    numSatellites: null);

/// flutter_map's [Marker] is a data class, not a widget: read the pins from
/// the rendered [MarkerLayer] and their icons from the widget tree.
List<Marker> _pins(WidgetTester tester) => tester
    .widgetList<MarkerLayer>(find.byType(MarkerLayer))
    .expand((layer) => layer.markers)
    .toList();

bool _hasGreyPinIcon(WidgetTester tester) => tester
    .widgetList<Icon>(find.byIcon(Icons.location_on))
    .any((icon) => icon.color == Colors.grey);

/// The grey fallback pin at [point], labelled to say what it marks.
void expectGreyPin(WidgetTester tester, LatLng point, String label) {
  final pins = _pins(tester);
  expect(
    pins.where((pin) => pin.point == point),
    hasLength(1),
    reason: 'expected a pin at $point, got ${pins.map((pin) => pin.point)}',
  );
  expect(_hasGreyPinIcon(tester), isTrue, reason: 'expected a grey pin icon');
  expect(find.text(label), findsOneWidget);
  expect(_greyJumpButton, findsOneWidget);
}

Finder get _greyJumpButton => find.byWidgetPredicate(
      (w) => w is FloatingActionButton && w.backgroundColor == Colors.grey,
    );

void expectNoFallbackPin(WidgetTester tester) {
  expect(find.text('Last GNSS lock'), findsNothing);
  expect(find.text('NZRA Field'), findsNothing);
  expect(_hasGreyPinIcon(tester), isFalse);
  expect(_greyJumpButton, findsNothing);
}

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
    expect(lockPositionFrom(_fix(hasFix: true, lat: null, lon: null), null),
        isNull);
  });

  test('lockPositionFrom: a zeroed (0,0) lock is not a position', () {
    // Connected-but-unlocked tracker: the fix-quality bit can be set while
    // the coordinates are still the firmware's zeroed placeholder. It must
    // never be recorded as a GNSS lock, nor hide a valid local lock.
    expect(lockPositionFrom(_fix(hasFix: true, lat: 0, lon: 0), null), isNull);
    expect(
      lockPositionFrom(
        _fix(hasFix: true, lat: 0, lon: 0),
        _fix(hasFix: true, lat: -36.5, lon: 174.5),
      ),
      (latitude: -36.5, longitude: 174.5),
    );
    // Off-range / non-finite coordinates are equally unusable.
    expect(
        lockPositionFrom(_fix(hasFix: true, lat: 91, lon: 174), null), isNull);
    expect(
        lockPositionFrom(_fix(hasFix: true, lat: double.nan, lon: 174), null),
        isNull);
  });

  test('isValidMapPosition / GpsFix.hasValidPosition', () {
    expect(isValidMapPosition(null, 174.0), isFalse);
    expect(isValidMapPosition(-37.0, null), isFalse);
    expect(isValidMapPosition(0, 0), isFalse);
    expect(isValidMapPosition(-37.0, 175.0), isTrue);
    expect(isValidMapPosition(-90, 180), isTrue);
    expect(isValidMapPosition(-90.1, 180), isFalse);
    expect(isValidMapPosition(-37.0, 180.1), isFalse);
    expect(isValidMapPosition(double.infinity, 175.0), isFalse);
    expect(_fix(hasFix: true, lat: -37.0, lon: 175.0).hasValidPosition, isTrue);
    expect(
        _fix(hasFix: false, lat: -37.0, lon: 175.0).hasValidPosition, isFalse);
    expect(_fix(hasFix: true, lat: 0, lon: 0).hasValidPosition, isFalse);
  });

  test('store: save/load round-trip', () async {
    final dir = await Directory.systemTemp.createTemp('gnsslock');
    addTearDown(() => dir.delete(recursive: true));
    final store = _tempStore(dir);

    expect(await store.load(), isNull); // no record yet
    await store.save(-37.5553827, 175.2427935);
    expect(await store.load(), (latitude: -37.5553827, longitude: 175.2427935));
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
    expect(map.options.initialCenter,
        LatLng(nzraLaunchField.latitude, nzraLaunchField.longitude));
    expect(find.byType(FlutterMap), findsOneWidget);
    expectGreyPin(
        tester,
        LatLng(nzraLaunchField.latitude, nzraLaunchField.longitude),
        'NZRA Field');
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
    expectGreyPin(
        tester, const LatLng(-37.5553827, 175.2427935), 'Last GNSS lock');

    // The grey pin is jumpable, just like the live pins.
    map.mapController!.move(const LatLng(0, 0), 10);
    await tester.pumpAndSettle();
    await tester.tap(_greyJumpButton);
    await tester.pumpAndSettle();
    expect(map.mapController!.camera.center,
        const LatLng(-37.5553827, 175.2427935));
  });

  testWidgets('live fix present: map centres on the fix, stale pin gone',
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
    expect(
      _pins(tester).map((pin) => pin.point),
      contains(const LatLng(-36.0, 174.0)),
    );
    expectNoFallbackPin(tester);
  });

  testWidgets('connected but unlocked (0,0) fix: last lock still shown',
      (tester) async {
    _settleView(tester);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LiveMapWidget(
            // A tracker is connected: its fix object exists but carries the
            // zeroed "no lock yet" position.
            latitude: 0,
            longitude: 0,
            tileProviderOverride: SolidTileProvider(),
            lastGnssLock: (latitude: -37.5553827, longitude: 175.2427935),
          ),
        ),
      ),
    );
    await settleMap(tester);

    final map = tester.widget<FlutterMap>(find.byType(FlutterMap));
    expect(map.options.initialCenter, const LatLng(-37.5553827, 175.2427935));
    expect(map.options.initialCenter, isNot(const LatLng(0, 0)));
    expectGreyPin(
        tester, const LatLng(-37.5553827, 175.2427935), 'Last GNSS lock');
  });

  testWidgets('connected but unlocked (0,0) fix, no record: NZRA field',
      (tester) async {
    _settleView(tester);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LiveMapWidget(
            latitude: 0,
            longitude: 0,
            tileProviderOverride: SolidTileProvider(),
          ),
        ),
      ),
    );
    await settleMap(tester);

    final map = tester.widget<FlutterMap>(find.byType(FlutterMap));
    expect(map.options.initialCenter,
        LatLng(nzraLaunchField.latitude, nzraLaunchField.longitude));
    expectGreyPin(
        tester,
        LatLng(nzraLaunchField.latitude, nzraLaunchField.longitude),
        'NZRA Field');
  });

  testWidgets('invalid fix arriving later does not steal the camera',
      (tester) async {
    _settleView(tester);
    const record = (latitude: -37.5, longitude: 175.2);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LiveMapWidget(
            latitude: null,
            longitude: null,
            tileProviderOverride: SolidTileProvider(),
            lastGnssLock: record,
          ),
        ),
      ),
    );
    await settleMap(tester);
    FlutterMap map() => tester.widget<FlutterMap>(find.byType(FlutterMap));
    expect(map().mapController!.camera.center,
        LatLng(record.latitude, record.longitude));
    expectGreyPin(
        tester, LatLng(record.latitude, record.longitude), 'Last GNSS lock');

    // First telemetry from the connected tracker: fix present, (0,0).
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LiveMapWidget(
            latitude: 0,
            longitude: 0,
            tileProviderOverride: SolidTileProvider(),
            lastGnssLock: record,
          ),
        ),
      ),
    );
    await settleMap(tester);
    expect(map().mapController!.camera.center,
        LatLng(record.latitude, record.longitude));
    expectGreyPin(
        tester, LatLng(record.latitude, record.longitude), 'Last GNSS lock');

    // A real lock arrives: the one-shot auto-center follows it as before.
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LiveMapWidget(
            latitude: -36.0,
            longitude: 174.0,
            tileProviderOverride: SolidTileProvider(),
            lastGnssLock: record,
          ),
        ),
      ),
    );
    await settleMap(tester);
    expect(map().mapController!.camera.center, const LatLng(-36.0, 174.0));
    expectNoFallbackPin(tester);
  });
}

void _settleView(WidgetTester tester) {
  tester.view.physicalSize = const Size(800, 600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
}
