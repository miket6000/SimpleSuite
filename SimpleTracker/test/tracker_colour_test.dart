import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gps_tracker/models/lora_config.dart';
import 'package:gps_tracker/models/tracker_colors.dart';
import 'package:gps_tracker/models/tracker_record.dart';
import 'package:gps_tracker/providers/tracker_provider.dart';
import 'package:gps_tracker/providers/tracker_registry.dart';
import 'package:gps_tracker/providers/tracker_registry_store.dart';
import 'package:gps_tracker/screens/overview_screen.dart';
import 'package:gps_tracker/widgets/live_map_widget.dart';
import 'package:provider/provider.dart';

import 'map_test_helpers.dart';

/// The tracker colour feature: a palette id persisted on the registry
/// record next to the name, a colour chip on the discovery row, and the
/// assigned colour on the live tracker's map pin (icon + label box).

const _green = Color(0xFF43A047);

/// In-memory store for the widget test: real dart:io completions are not
/// delivered inside testWidgets' fake-async zone. Persistence itself is
/// covered by the plain store/registry tests.
final class _MemoryRegistryStore extends TrackerRegistryStore {
  _MemoryRegistryStore()
      : super(fileFactory: () async => File('unused-tracker-registry.json'));

  List<TrackerRecord> saved = [];

  @override
  Future<TrackerLoadResult> load() async => TrackerLoadResult({
        for (final record in saved) record.uid: record,
      });

  @override
  Future<void> save(Iterable<TrackerRecord> records) async {
    saved = List<TrackerRecord>.of(records);
  }
}

/// Test provider that exposes a fixed discovered-device list without
/// driving a scripted serial device — the colour UI only needs the rows.
final class _ListedDevicesProvider extends TrackerProvider {
  _ListedDevicesProvider(this._devices, {required TrackerRegistry registry})
      : super(trackerRegistry: registry);

  final Map<String, DiscoveredDevice> _devices;

  @override
  Map<String, DiscoveredDevice> get discoveredDevices => _devices;
}

TrackerRegistry _registryOn(TrackerRegistryStore store) =>
    TrackerRegistry(store: store);

Future<void> _waitFor(bool Function() ready) async {
  final deadline = DateTime.now().add(const Duration(seconds: 2));
  while (!ready() && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

/// Widget tests pump at 800x1600: the colour sheet is ~13 rows tall and
/// the modal bottom sheet caps at 9/16 of the surface height — at the
/// 600-high default the palette would scroll (rows below the fold are
/// not tappable in tests).
void _tallView(WidgetTester tester) {
  tester.view.physicalSize = const Size(800, 1600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
}

void main() {
  late Directory dir;
  late TrackerRegistryStore store;
  late TrackerRegistry registry;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('tracker-colour');
    store = TrackerRegistryStore(
      fileFactory: () async => File('${dir.path}/tracker-registry.json'),
    );
    registry = _registryOn(store);
  });

  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  test('colour round-trips through the provider, the store and a restart',
      () async {
    const uid = 'ecceb7e8';
    final provider = TrackerProvider(trackerRegistry: registry);
    addTearDown(provider.dispose);

    expect(provider.trackerColorIdFor(uid), isNull);
    expect(provider.trackerColorFor(uid), isNull);

    await provider.setTrackerColor(uid, 'green');
    expect(provider.trackerColorIdFor(uid), 'green');
    expect(provider.trackerColorFor(uid), _green);
    await registry.flush();
    expect((await store.load()).records[uid]?.color, 'green');

    final restarted = TrackerProvider(trackerRegistry: _registryOn(store));
    addTearDown(restarted.dispose);
    await _waitFor(() => restarted.trackerColorIdFor(uid) == 'green');
    expect(restarted.trackerColorFor(uid), _green);
  });

  test('a null or empty colour clears it; the record and its facts stay',
      () async {
    const uid = 'aaaaaaaa';
    final provider = TrackerProvider(trackerRegistry: registry);
    addTearDown(provider.dispose);

    await provider.setTrackerName(uid, 'Alpha');
    await provider.setTrackerColor(uid, 'pink');
    expect(provider.trackerColorIdFor(uid), 'pink');
    await provider.setTrackerColor(uid, '   ');

    expect(provider.trackerColorIdFor(uid), isNull);
    expect(provider.trackerNameFor(uid), 'Alpha');
    await registry.flush();
    final record = (await store.load()).records[uid]!;
    expect(record.color, isNull);
    expect(record.name, 'Alpha');
  });

  test('a colour alone is a record (a never-heard tracker can be coloured)',
      () async {
    final provider = TrackerProvider(trackerRegistry: registry);
    addTearDown(provider.dispose);

    await provider.setTrackerColor('bbbbbbbb', 'teal');
    expect(provider.trackerColorIdFor('bbbbbbbb'), 'teal');
    await registry.flush();
    expect((await store.load()).records['bbbbbbbb']?.color, 'teal');
  });

  test('an unknown palette id is kept on the record but resolves to null', () {
    final record =
        TrackerRecord.tryFromJson({'uid': 'ecceb7e8', 'color': 'chartreuse'})!;
    expect(record.color, 'chartreuse');
    expect(TrackerColors.byId(record.color), isNull);
  });

  test('the record codec round-trips a colour', () {
    final record = TrackerRecord(uid: 'ecceb7e8', color: 'purple');
    final decoded = TrackerRecord.tryFromJson(record.toJson())!;
    expect(decoded.color, 'purple');
  });

  test('the palette has no blue (the ground-station pin colour)', () {
    for (final option in TrackerColors.all) {
      expect(option.color, isNot(Colors.blue),
          reason: '${option.label} must not look like the ground station');
    }
  });

  testWidgets('long press offers Set colour; picking one colours the row',
      (tester) async {
    _tallView(tester);
    const uid = 'ecceb7e8';
    final memoryStore = _MemoryRegistryStore();
    final registry = _registryOn(memoryStore);
    final provider = _ListedDevicesProvider(
      {uid: DiscoveredDevice(uid: uid, rssi: -70)},
      registry: registry,
    );
    addTearDown(provider.dispose);

    await tester.pumpWidget(
      ChangeNotifierProvider<TrackerProvider>.value(
        value: provider,
        child: const MaterialApp(home: Scaffold(body: OverviewScreen())),
      ),
    );
    // Provider has a 1 Hz refresh timer, so use bounded pumps here rather
    // than pumpAndSettle (which would chase that timer).
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump();

    expect(provider.trackerColorIdFor(uid), isNull);
    // The chip is always present: unassigned shows the default red.
    expect(_chip(tester, TrackerColors.defaultColor), findsOneWidget);
    expect(_chip(tester, _green), findsNothing);

    await tester.longPress(find.text(uid));
    // The bottom sheet's slide-up transition is ~250 ms; a short pump
    // leaves the second row below the fold (its tap would miss).
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Rename'), findsOneWidget);
    expect(find.text('Set colour'), findsOneWidget);

    await tester.tap(find.text('Set colour'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('$uid — colour'), findsOneWidget);
    expect(find.text('None'), findsOneWidget);
    expect(find.text('Green'), findsOneWidget);

    await tester.tap(find.text('Green'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(provider.trackerColorIdFor(uid), 'green');
    expect(provider.trackerColorFor(uid), _green);
    // The row now renders the chip…
    expect(_chip(tester, _green), findsOneWidget);
    // …and the choice is persisted.
    await registry.flush();
    expect(memoryStore.saved.firstWhere((r) => r.uid == uid).color, 'green');
  });

  testWidgets('None clears the colour again', (tester) async {
    _tallView(tester);
    const uid = 'ecceb7e8';
    final registry = _registryOn(_MemoryRegistryStore());
    final provider = _ListedDevicesProvider(
      {uid: DiscoveredDevice(uid: uid, rssi: -70)},
      registry: registry,
    );
    addTearDown(provider.dispose);
    await provider.setTrackerColor(uid, 'green');

    await tester.pumpWidget(
      ChangeNotifierProvider<TrackerProvider>.value(
        value: provider,
        child: const MaterialApp(home: Scaffold(body: OverviewScreen())),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(_chip(tester, _green), findsOneWidget);

    await tester.longPress(find.text(uid));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Set colour'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('None'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(provider.trackerColorIdFor(uid), isNull);
    expect(_chip(tester, TrackerColors.defaultColor), findsOneWidget);
    expect(_chip(tester, _green), findsNothing);
  });

  testWidgets('the live tracker pin uses the assigned colour', (tester) async {
    tester.view.physicalSize = const Size(800, 600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    Future<void> pumpWith(Color? color) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LiveMapWidget(
              latitude: -37.55,
              longitude: 175.24,
              trackerLabel: 'Rocket A',
              trackerColor: color,
              tileProviderOverride: SolidTileProvider(),
            ),
          ),
        ),
      );
      await settleMap(tester);
    }

    // Default: the palette-Red default — pin, chip and jump button.
    await pumpWith(null);
    expect(_pinColors(tester), [TrackerColors.defaultColor]);
    expect(
        _trackerJumpButton(tester, TrackerColors.defaultColor), findsOneWidget);

    // Assigned: the palette colour on the live pin (icon and label box)
    // and on the jump-to-tracker button.
    await pumpWith(_green);
    expect(_pinColors(tester), [_green]);
    expect(_trackerJumpButton(tester, _green), findsOneWidget);

    // Ground station and grey lost pins are untouched by this feature:
    // a last-known-only view stays grey even with a colour assigned.
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LiveMapWidget(
            lastKnownTrackerLatitude: -37.55,
            lastKnownTrackerLongitude: 175.24,
            latitude: null,
            longitude: null,
            trackerLabel: 'Rocket A',
            trackerColor: _green,
            tileProviderOverride: SolidTileProvider(),
          ),
        ),
      ),
    );
    await settleMap(tester);
    expect(_pinColors(tester), [Colors.grey]);
  });
}

/// The colour chip of the discovery row(s): a rounded-square Container
/// with the given colour. Distinguishes it from the menu sheet's swatch
/// (18 dp with a radio beside it) by the 14 dp size.
Finder _chip(WidgetTester tester, Color color) => find.byWidgetPredicate(
      (w) =>
          w is Container &&
          w.constraints?.maxWidth == 14 &&
          (w.decoration as BoxDecoration?)?.color == color,
    );

/// The jump-to-tracker FAB with the given background colour. It only
/// exists with a live tracker fix; the ground-station (blue) and stale
/// (grey) buttons are separate widgets.
Finder _trackerJumpButton(WidgetTester tester, Color color) =>
    find.byWidgetPredicate(
      (w) => w is FloatingActionButton && w.backgroundColor == color,
    );

/// The colours of every rendered location pin, in layer order. The map's
/// jump buttons also draw Icons.location_on in white at 20 dp — filter
/// to the marker's 40 dp pin icon.
List<Color?> _pinColors(WidgetTester tester) => tester
    .widgetList<Icon>(find.byIcon(Icons.location_on))
    .where((icon) => icon.size == 40)
    .map((icon) => icon.color)
    .toList();
