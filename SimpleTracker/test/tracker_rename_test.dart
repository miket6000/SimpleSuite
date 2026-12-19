import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gps_tracker/models/app_state.dart';
import 'package:gps_tracker/models/lora_config.dart';
import 'package:gps_tracker/models/tracker_record.dart';
import 'package:gps_tracker/providers/tracker_provider.dart';
import 'package:gps_tracker/providers/tracker_registry.dart';
import 'package:gps_tracker/providers/tracker_registry_store.dart';
import 'package:gps_tracker/screens/overview_screen.dart';
import 'package:gps_tracker/ui/tile_catalog.dart';
import 'package:provider/provider.dart';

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

/// Store whose startup load completes only after [release] — lets a test
/// land a rename while the load is still pending.
final class _GatedRegistryStore extends TrackerRegistryStore {
  _GatedRegistryStore(this._initial)
      : super(fileFactory: () async => File('gated-tracker-registry.json'));

  final Map<String, TrackerRecord> _initial;
  List<TrackerRecord> saved = [];
  Completer<void>? _gate = Completer<void>();

  void release() {
    _gate?.complete();
    _gate = null;
  }

  @override
  Future<TrackerLoadResult> load() async {
    if (_gate != null) await _gate!.future;
    return TrackerLoadResult(Map<String, TrackerRecord>.of(_initial));
  }

  @override
  Future<void> save(Iterable<TrackerRecord> records) async {
    saved = List<TrackerRecord>.of(records);
  }
}

/// Test provider that exposes a fixed discovered-device list without
/// driving a scripted serial device — the rename UI only needs the rows.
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

void main() {
  late Directory dir;
  late TrackerRegistryStore store;
  late TrackerRegistry registry;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('tracker-rename');
    store = TrackerRegistryStore(
      fileFactory: () async => File('${dir.path}/tracker-registry.json'),
    );
    registry = _registryOn(store);
  });

  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  test('display falls back to uid; names survive a provider restart', () async {
    const uid = 'ecceb7e8';
    final provider = TrackerProvider(trackerRegistry: registry);
    addTearDown(provider.dispose);

    expect(provider.trackerNameFor(uid), isNull);
    expect(provider.displayNameFor(uid), uid);
    expect(provider.displayNameFor(null), isNull);

    await provider.setTrackerName(uid, '  Rocket A  ');
    expect(provider.trackerNameFor(uid), 'Rocket A');
    expect(provider.displayNameFor(uid), 'Rocket A');
    await registry.flush();
    final persisted = (await store.load()).records;
    expect(persisted[uid]?.name, 'Rocket A');

    final restarted = TrackerProvider(
        trackerRegistry: _registryOn(store));
    addTearDown(restarted.dispose);
    await _waitFor(() => restarted.displayNameFor(uid) == 'Rocket A');
    expect(restarted.trackerNameFor(uid), 'Rocket A');
    // Unnamed trackers are unaffected.
    expect(restarted.displayNameFor('11223344'), '11223344');
  });

  test('an empty name clears the label', () async {
    final provider = TrackerProvider(trackerRegistry: registry);
    addTearDown(provider.dispose);

    await provider.setTrackerName('aaaaaaaa', 'Alpha');
    expect(provider.displayNameFor('aaaaaaaa'), 'Alpha');
    await provider.setTrackerName('aaaaaaaa', '   ');

    expect(provider.trackerNameFor('aaaaaaaa'), isNull);
    expect(provider.displayNameFor('aaaaaaaa'), 'aaaaaaaa');
    await registry.flush();
    // The record stays (its other facts are kept); the name does not.
    expect((await store.load()).records['aaaaaaaa']?.name, isNull);
  });

  test('a rename during the startup load does not drop other names', () async {
    final gated = _GatedRegistryStore({
      'bbbbbbbb': TrackerRecord(uid: 'bbbbbbbb', name: 'Bravo'),
    });
    final provider = TrackerProvider(trackerRegistry: _registryOn(gated));
    addTearDown(provider.dispose);

    // The rename lands while the load is still gated: it must not be
    // clobbered when the load lands, and the load's other names must
    // arrive too (the registry merges instead of replacing).
    await provider.setTrackerName('aaaaaaaa', 'Alpha');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    gated.release();
    await _waitFor(() => provider.displayNameFor('bbbbbbbb') == 'Bravo');

    expect(provider.displayNameFor('aaaaaaaa'), 'Alpha');
    expect(provider.displayNameFor('bbbbbbbb'), 'Bravo');
    final saved = {for (final r in gated.saved) r.uid: r.name};
    expect(saved['aaaaaaaa'], 'Alpha');
    expect(saved['bbbbbbbb'], 'Bravo');
  });

  test('Remote UID tile prefers the assigned name', () {
    TileSnapshot snapshot(String? label) => TileSnapshot(
          connected: true,
          telemetry: null,
          remoteFix: null,
          lastPacketAge: null,
          remoteOnline: false,
          state: TrackerState.idle,
          groundStationUid: null,
          selectedRemoteUid: 'ecceb7e8',
          selectedRemoteLabel: label,
        );
    final tile = TileCatalog.all.firstWhere((t) => t.key == 'remote_uid');

    expect(tile.value(snapshot('Rocket A')), 'Rocket A');
    expect(tile.value(snapshot(null)), 'ecceb7e8');
  });

  testWidgets('long press opens a menu with Rename first, then renames',
      (tester) async {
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

    expect(find.text(uid), findsOneWidget);
    await tester.longPress(find.text(uid));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Rename'), findsOneWidget);

    await tester.tap(find.text('Rename'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Rename tracker'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'Rocket A');
    await tester.tap(find.text('Save'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(provider.trackerNameFor(uid), 'Rocket A');
    expect(find.text('Rocket A'), findsOneWidget);
    expect(find.text(uid), findsNothing);
    await registry.flush();
    expect(memoryStore.saved.firstWhere((r) => r.uid == uid).name, 'Rocket A');
  });
}
