import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gps_tracker/models/app_state.dart';
import 'package:gps_tracker/models/lora_config.dart';
import 'package:gps_tracker/providers/tracker_name_store.dart';
import 'package:gps_tracker/providers/tracker_provider.dart';
import 'package:gps_tracker/screens/overview_screen.dart';
import 'package:gps_tracker/ui/tile_catalog.dart';
import 'package:provider/provider.dart';

/// In-memory store for the widget test: real dart:io completions are not
/// delivered inside testWidgets' fake-async zone. Persistence itself is
/// covered by the plain store/provider tests.
final class _MemoryNameStore extends TrackerNameStore {
  Map<String, String> names = {};

  _MemoryNameStore()
      : super(fileFactory: () async => File('unused-tracker-names.properties'));

  @override
  Future<Map<String, String>> load() async => Map<String, String>.from(names);

  @override
  Future<void> save(Map<String, String> values) async {
    names = Map<String, String>.from(values);
  }
}

/// Store whose startup load completes only after [release] — lets a test
/// land a rename while the load is still pending.
final class _GatedNameStore extends TrackerNameStore {
  _GatedNameStore(this._initial)
      : super(fileFactory: () async => File('gated-tracker-names.properties'));

  final Map<String, String> _initial;
  final Map<String, String> saved = {};
  Completer<void>? _gate = Completer<void>();

  void release() {
    _gate?.complete();
    _gate = null;
  }

  @override
  Future<Map<String, String>> load() async {
    if (_gate != null) await _gate!.future;
    return Map<String, String>.from(_initial);
  }

  @override
  Future<void> save(Map<String, String> values) async {
    saved
      ..clear()
      ..addAll(values);
  }
}

/// Test provider that exposes a fixed discovered-device list without
/// driving a scripted serial device — the rename UI only needs the rows.
final class _ListedDevicesProvider extends TrackerProvider {
  _ListedDevicesProvider(this._devices, {required TrackerNameStore store})
      : super(trackerNameStore: store);

  final Map<String, DiscoveredDevice> _devices;

  @override
  Map<String, DiscoveredDevice> get discoveredDevices => _devices;
}

Future<void> _waitFor(bool Function() ready) async {
  final deadline = DateTime.now().add(const Duration(seconds: 2));
  while (!ready() && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  late Directory dir;
  late TrackerNameStore store;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('tracker-rename');
    store = TrackerNameStore(
      fileFactory: () async => File('${dir.path}/tracker-names.properties'),
    );
  });

  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  test('display falls back to uid; names survive a provider restart', () async {
    const uid = 'ecceb7e8';
    final provider = TrackerProvider(trackerNameStore: store);
    addTearDown(provider.dispose);

    expect(provider.trackerNameFor(uid), isNull);
    expect(provider.displayNameFor(uid), uid);
    expect(provider.displayNameFor(null), isNull);

    await provider.setTrackerName(uid, '  Rocket A  ');
    expect(provider.trackerNameFor(uid), 'Rocket A');
    expect(provider.displayNameFor(uid), 'Rocket A');
    expect((await store.load())[uid], 'Rocket A');

    final restarted = TrackerProvider(trackerNameStore: store);
    addTearDown(restarted.dispose);
    await _waitFor(() => restarted.displayNameFor(uid) == 'Rocket A');
    expect(restarted.trackerNameFor(uid), 'Rocket A');
    // Unnamed trackers are unaffected.
    expect(restarted.displayNameFor('11223344'), '11223344');
  });

  test('an empty name clears the label', () async {
    final provider = TrackerProvider(trackerNameStore: store);
    addTearDown(provider.dispose);

    await provider.setTrackerName('aaaaaaaa', 'Alpha');
    expect(provider.displayNameFor('aaaaaaaa'), 'Alpha');
    await provider.setTrackerName('aaaaaaaa', '   ');

    expect(provider.trackerNameFor('aaaaaaaa'), isNull);
    expect(provider.displayNameFor('aaaaaaaa'), 'aaaaaaaa');
    expect(await store.load(), isEmpty);
  });

  test('a rename during the startup load does not drop other names', () async {
    final gated = _GatedNameStore({'bbbbbbbb': 'Bravo'});
    final provider = TrackerProvider(trackerNameStore: gated);
    addTearDown(provider.dispose);

    // The rename lands while the load is still gated: it must queue
    // behind the load, not race it (otherwise the load is skipped and
    // 'bbbbbbbb' never makes it into memory or the file).
    final rename = provider.setTrackerName('aaaaaaaa', 'Alpha');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    gated.release();
    await rename;

    expect(provider.displayNameFor('aaaaaaaa'), 'Alpha');
    expect(provider.displayNameFor('bbbbbbbb'), 'Bravo');
    expect(gated.saved['aaaaaaaa'], 'Alpha');
    expect(gated.saved['bbbbbbbb'], 'Bravo');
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
    final memoryStore = _MemoryNameStore();
    final provider = _ListedDevicesProvider(
      {uid: DiscoveredDevice(uid: uid, rssi: -70)},
      store: memoryStore,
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
    expect(memoryStore.names[uid], 'Rocket A');
  });
}
