import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gps_tracker/models/gps_fix.dart';
import 'package:gps_tracker/models/tracker_record.dart';
import 'package:gps_tracker/providers/tracker_registry.dart';
import 'package:gps_tracker/providers/tracker_registry_store.dart';

/// The durable tracker registry: one record per uid carrying channel,
/// name, last-seen and last position. These tests cover the record
/// codec, the JSON store (including the legacy-name migration) and the
/// registry's sighting/name/fallback behaviour.

GpsFix _fix({bool? hasFix, double? lat, double? lon, double? alt}) => GpsFix(
    hasFix: hasFix,
    timestamp: null,
    latitude: lat,
    longitude: lon,
    altitude: alt,
    numSatellites: null);

TrackerRegistryStore _tempStore(Directory dir,
        [String name = 'tracker-registry.json']) =>
    TrackerRegistryStore(
        fileFactory: () async => File('${dir.path}/$name'));

/// Store whose startup load completes only after [release], serving a
/// deep copy of [seed] so registry mutations cannot touch the fixture.
final class _GatedStore extends TrackerRegistryStore {
  _GatedStore(Map<String, TrackerRecord> seed)
      : _seed = {
          for (final e in seed.entries)
            e.key: TrackerRecord.tryFromJson(e.value.toJson())!,
        },
        super(fileFactory: () async => File('gated-tracker-registry.json'));

  final Map<String, TrackerRecord> _seed;
  Completer<void>? _gate = Completer<void>();

  void release() {
    _gate?.complete();
    _gate = null;
  }

  @override
  Future<TrackerLoadResult> load() async {
    if (_gate != null) await _gate!.future;
    return TrackerLoadResult(Map<String, TrackerRecord>.of(_seed));
  }
}

/// The startup load is asynchronous; wait until the registry has it.
Future<void> _waitForLoaded(TrackerRegistry registry) async {
  final deadline = DateTime.now().add(const Duration(seconds: 2));
  while (!registry.loaded && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

/// True when [file] can actually be opened for reading.
Future<bool> _readable(File file) async {
  try {
    await file.openRead().first;
    return true;
  } catch (_) {
    return false;
  }
}

void main() {
  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
  });

  group('TrackerRecord codec', () {
    test('round-trips every field', () {
      final record = TrackerRecord(
        uid: 'ecceb7e8',
        name: 'Rocket A',
        channel: 7,
        lastSeen: DateTime.utc(2026, 12, 19, 3, 4, 5),
        lastLatitude: -37.5553827,
        lastLongitude: 175.2427935,
        lastAltitude: 123.5,
      );
      final back = TrackerRecord.tryFromJson(record.toJson())!;
      expect(back.uid, 'ecceb7e8');
      expect(back.name, 'Rocket A');
      expect(back.channel, 7);
      expect(back.isGroundStation, isFalse);
      expect(back.lastSeen, record.lastSeen);
      expect(back.lastLatitude, -37.5553827);
      expect(back.lastLongitude, 175.2427935);
      expect(back.lastAltitude, 123.5);
      expect(back.hasPosition, isTrue);
      expect(back.channelLabel, 'CH7');
    });

    test('ground station flag and unknown channel survive', () {
      final record = TrackerRecord(uid: 'd0f85e68', isGroundStation: true);
      final back = TrackerRecord.tryFromJson(record.toJson())!;
      expect(back.isGroundStation, isTrue);
      expect(back.channel, isNull);
      expect(back.channelLabel, 'CH—');
      expect(back.lastSeen, isNull);
      expect(back.hasPosition, isFalse);
    });

    test('malformed entries decode to null', () {
      expect(TrackerRecord.tryFromJson(null), isNull);
      expect(TrackerRecord.tryFromJson({'uid': ''}), isNull);
      expect(TrackerRecord.tryFromJson({'no-uid': 1}), isNull);
      expect(TrackerRecord.tryFromJson({'uid': 7}), isNull);
      // A bad timestamp is dropped, the rest of the record survives.
      final back =
          TrackerRecord.tryFromJson({'uid': 'aa', 'lastSeen': 'garbage'})!;
      expect(back.uid, 'aa');
      expect(back.lastSeen, isNull);
    });
  });

  group('TrackerRegistryStore', () {
    test('save/load round-trip', () async {
      final dir = await Directory.systemTemp.createTemp('trackerreg');
      addTearDown(() => dir.delete(recursive: true));
      final store = _tempStore(dir);

      expect((await store.load()).records, isEmpty); // no file yet
      await store.save([
        TrackerRecord(
          uid: 'ecceb7e8',
          name: 'Rocket A',
          channel: 7,
          lastSeen: DateTime.utc(2026, 12, 19),
          lastLatitude: -37.5,
          lastLongitude: 175.2,
          lastAltitude: 42,
        ),
        TrackerRecord(uid: 'd0f85e68', isGroundStation: true),
      ]);
      final loaded = (await store.load()).records;
      expect(loaded.keys, unorderedEquals(['ecceb7e8', 'd0f85e68']));
      expect(loaded['ecceb7e8']!.name, 'Rocket A');
      expect(loaded['ecceb7e8']!.channel, 7);
      expect(loaded['ecceb7e8']!.lastAltitude, 42);
      expect(loaded['d0f85e68']!.isGroundStation, isTrue);
      // The temp file used for the atomic write is gone after the rename.
      expect(File('${dir.path}/tracker-registry.json.tmp').existsSync(),
          isFalse);
    });

    test('malformed documents are corrupt; valid ones never are', () async {
      final dir = await Directory.systemTemp.createTemp('trackerreg');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/tracker-registry.json');

      await file.writeAsString('not json at all');
      expect((await _tempStore(dir).load()).corrupt, isTrue);
      await file.writeAsString('{"version":1}'); // no trackers list
      expect((await _tempStore(dir).load()).corrupt, isTrue);

      // A valid empty registry is NOT corrupt (no quarantine).
      await file.writeAsString('{"version":1,"trackers":[]}');
      final empty = await _tempStore(dir).load();
      expect(empty.corrupt, isFalse);
      expect(empty.records, isEmpty);

      // One broken entry loses itself, not the others.
      await file.writeAsString(
          '{"version":1,"trackers":[{"uid":"aa"},{"uid":3},{"uid":"bb"}]}');
      expect((await _tempStore(dir).load()).records.keys, ['aa', 'bb']);
    });

    test('a corrupt file is quarantined and marked unsafe to persist',
        () async {
      final dir = await Directory.systemTemp.createTemp('trackerreg');
      addTearDown(() => dir.delete(recursive: true));
      await File('${dir.path}/tracker-registry.json')
          .writeAsString('{"version":1,"trackers":[{"uid":"aa"}');
      final result = await _tempStore(dir).load();
      expect(result.corrupt, isTrue);
      expect(result.unsafeToPersist, isTrue);
      expect(result.records, isEmpty);
      // The unreadable file was moved aside, not destroyed.
      expect(File('${dir.path}/tracker-registry.json').existsSync(), isFalse);
      expect(File('${dir.path}/tracker-registry.json.bad').existsSync(),
          isTrue);
    });

    test('an unreadable file is never overwritten with an empty registry',
        () async {
      final dir = await Directory.systemTemp.createTemp('trackerreg');
      addTearDown(() => dir.delete(recursive: true));
      final store = TrackerRegistryStore(
          fileFactory: () async => throw Exception('volume not mounted'));
      final result = await store.load();
      expect(result.readFailed, isTrue);
      expect(result.unsafeToPersist, isTrue);
      // The registry must not persist over an unreadable file: the
      // startup save is skipped and the in-memory state stays intact.
      final registry = TrackerRegistry(store: store);
      addTearDown(registry.dispose);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(registry.loaded, isTrue);
      registry.setName('ecceb7e8', 'Rocket A');
      expect(registry.nameFor('ecceb7e8'), 'Rocket A');
    });

    test('legacy tracker-names.properties is imported once', () async {
      final dir = await Directory.systemTemp.createTemp('trackerreg');
      addTearDown(() => dir.delete(recursive: true));
      await File('${dir.path}/tracker-names.properties').writeAsString(
          '# SimpleTracker tracker names\n'
          'ecceb7e8=Rocket%20A\n'
          '11223344=Charlie\n');

      final store = _tempStore(dir);
      final records = (await store.load()).records;
      expect(records.keys, unorderedEquals(['ecceb7e8', '11223344']));
      expect(records['ecceb7e8']!.name, 'Rocket A');
      expect(records['11223344']!.name, 'Charlie');
      expect(records['ecceb7e8']!.lastSeen, isNull); // never seen live yet

      // The migration persisted the registry file: a second load reads it
      // instead of re-importing (and would not clobber newer names).
      final second = (await store.load()).records;
      expect(second.keys, unorderedEquals(records.keys));
    });

    test('a failed legacy import creates no registry file', () async {
      final dir = await Directory.systemTemp.createTemp('trackerreg');
      addTearDown(() => dir.delete(recursive: true));
      // Make the legacy names file unreadable: the import must abort and
      // create no registry file (so the import is retried next launch
      // instead of being masked by an empty registry).
      final legacy = File('${dir.path}/tracker-names.properties');
      await legacy.writeAsString('ecceb7e8=Rocket%20A\n');
      final chmod = await Process.run('chmod', ['000', legacy.path]);
      // Root ignores permission bits; only assert when the restriction
      // actually took effect.
      if (chmod.exitCode == 0 &&
          await legacy.exists() &&
          !await _readable(legacy)) {
        final result = await _tempStore(dir).load();
        expect(result.migrationAborted, isTrue);
        expect(result.unsafeToPersist, isTrue);
        expect(
            File('${dir.path}/tracker-registry.json').existsSync(), isFalse);
      }
    });
  });

  group('TrackerRegistry', () {
    test('observeSeen creates a record with channel and lastSeen',
        () async {
      final dir = await Directory.systemTemp.createTemp('trackerreg');
      addTearDown(() => dir.delete(recursive: true));
      final registry = TrackerRegistry(store: _tempStore(dir));
      addTearDown(registry.dispose);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(registry.loaded, isTrue);

      expect(registry.recordFor('ecceb7e8'), isNull);
      registry.observeSeen('ecceb7e8', channel: 7);
      final record = registry.recordFor('ecceb7e8')!;
      expect(record.channel, 7);
      expect(record.lastSeen, isNotNull);
      expect(record.hasPosition, isFalse);

      // A null channel never clobbers a known one.
      registry.observeSeen('ecceb7e8');
      expect(registry.recordFor('ecceb7e8')!.channel, 7);
    });

    test('observeFix records position; a zeroed fix is only a sighting',
        () async {
      final dir = await Directory.systemTemp.createTemp('trackerreg');
      addTearDown(() => dir.delete(recursive: true));
      final registry = TrackerRegistry(store: _tempStore(dir));
      addTearDown(registry.dispose);
      await Future<void>.delayed(const Duration(milliseconds: 10));

      // Connected but unlocked: fix present, coordinates zeroed.
      registry.observeFix('ecceb7e8', _fix(hasFix: true, lat: 0, lon: 0));
      final record = registry.recordFor('ecceb7e8')!;
      expect(record.lastSeen, isNotNull);
      expect(record.hasPosition, isFalse);

      // The first real lock lands.
      registry.observeFix('ecceb7e8',
          _fix(hasFix: true, lat: -37.5553827, lon: 175.2427935, alt: 150));
      final positioned = registry.recordFor('ecceb7e8')!;
      expect(positioned.lastLatitude, -37.5553827);
      expect(positioned.lastLongitude, 175.2427935);
      expect(positioned.lastAltitude, 150);

      // A later unpositioned packet must not wipe the last known place.
      registry.observeFix('ecceb7e8', _fix(hasFix: false));
      expect(registry.recordFor('ecceb7e8')!.hasPosition, isTrue);
    });

    test('ground station records carry the flag', () async {
      final dir = await Directory.systemTemp.createTemp('trackerreg');
      addTearDown(() => dir.delete(recursive: true));
      final registry = TrackerRegistry(store: _tempStore(dir));
      addTearDown(registry.dispose);
      await Future<void>.delayed(const Duration(milliseconds: 10));

      registry.observeFix('d0f85e68',
          _fix(hasFix: true, lat: -36.5, lon: 174.5, alt: 60),
          isGroundStation: true);
      final gs = registry.recordFor('d0f85e68')!;
      expect(gs.isGroundStation, isTrue);
      expect(gs.hasPosition, isTrue);
    });

    test('groundStationRecord: found by flag, not by the live uid',
        () async {
      final dir = await Directory.systemTemp.createTemp('trackerreg');
      addTearDown(() => dir.delete(recursive: true));
      final registry = TrackerRegistry(store: _tempStore(dir));
      addTearDown(registry.dispose);
      await Future<void>.delayed(const Duration(milliseconds: 10));

      // No station heard yet.
      expect(registry.groundStationRecord(), isNull);

      // Both heard: the flagged record is the station's, whatever uid it
      // carries (the HELLO uid disappears on unplug — the flag stays).
      registry.observeFix('ecceb7e8',
          _fix(hasFix: true, lat: -37.0, lon: 175.0));
      registry.observeFix('d0f85e68',
          _fix(hasFix: true, lat: -36.5, lon: 174.5),
          isGroundStation: true);
      expect(registry.groundStationRecord()!.uid, 'd0f85e68');
    });

    test('a sighting during the load keeps the file position and name',
        () async {
      final dir = await Directory.systemTemp.createTemp('trackerreg');
      addTearDown(() => dir.delete(recursive: true));
      // Seed the file with a rich record, then gate the load.
      final store = TrackerRegistryStore(
          fileFactory: () async => File('${dir.path}/tracker-registry.json'));
      final seeder = TrackerRegistry(store: store);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      seeder.observeFix('ecceb7e8',
          _fix(hasFix: true, lat: -37.5553827, lon: 175.2427935, alt: 150));
      seeder.observeSeen('ecceb7e8', channel: 7);
      seeder.setName('ecceb7e8', 'Rocket A');
      await seeder.flush();
      seeder.dispose();

      final gated = _GatedStore((await store.load()).records);
      final registry = TrackerRegistry(store: gated);
      addTearDown(registry.dispose);
      // An early sighting creates a bare in-memory record while the load
      // is still pending.
      registry.observeSeen('ecceb7e8');
      expect(registry.recordFor('ecceb7e8')!.hasPosition, isFalse);
      gated.release();
      await _waitForLoaded(registry);

      // The merge filled the unknown fields from the file — the last
      // known position of the previous run survives the early sighting.
      final record = registry.recordFor('ecceb7e8')!;
      expect(record.name, 'Rocket A');
      expect(record.channel, 7);
      expect(record.lastLatitude, -37.5553827);
      expect(record.lastAltitude, 150);
      // The in-memory sighting stays the newer lastSeen.
      expect(record.lastSeen, isNotNull);
    });

    test('fallbackRecord: newest tracker wins, ground station is fallback',
        () async {
      final dir = await Directory.systemTemp.createTemp('trackerreg');
      addTearDown(() => dir.delete(recursive: true));
      final registry = TrackerRegistry(store: _tempStore(dir));
      addTearDown(registry.dispose);
      await Future<void>.delayed(const Duration(milliseconds: 10));

      // Nothing positioned yet.
      expect(registry.fallbackRecord(), isNull);

      registry.observeFix('d0f85e68',
          _fix(hasFix: true, lat: -36.0, lon: 174.0),
          isGroundStation: true);
      expect(registry.fallbackRecord()!.uid, 'd0f85e68');

      // A tracker, even seen earlier, outranks the ground station.
      registry.observeFix('ecceb7e8',
          _fix(hasFix: true, lat: -37.0, lon: 175.0));
      expect(registry.fallbackRecord()!.uid, 'ecceb7e8');

      // Two positioned trackers: the more recent sighting wins (real
      // delays keep the lastSeen timestamps distinct).
      await Future<void>.delayed(const Duration(milliseconds: 5));
      registry.observeFix('aaaaaaa1',
          _fix(hasFix: true, lat: -38.0, lon: 176.0));
      expect(registry.fallbackRecord()!.uid, 'aaaaaaa1');
      await Future<void>.delayed(const Duration(milliseconds: 5));
      registry.observeFix('aaaaaaa2',
          _fix(hasFix: true, lat: -38.5, lon: 176.5));
      expect(registry.fallbackRecord()!.uid, 'aaaaaaa2');
    });

    test('setName persists through the debounced save', () async {
      final dir = await Directory.systemTemp.createTemp('trackerreg');
      addTearDown(() => dir.delete(recursive: true));
      final store = _tempStore(dir);
      final registry = TrackerRegistry(store: store);
      addTearDown(registry.dispose);
      await Future<void>.delayed(const Duration(milliseconds: 10));

      registry.setName('ecceb7e8', 'Rocket A');
      expect(registry.nameFor('ecceb7e8'), 'Rocket A');
      // The debounced write has not fired yet; the flush forces it.
      expect((await store.load()).records, isEmpty);
      await registry.flush();
      final persisted = (await store.load()).records;
      expect(persisted['ecceb7e8']?.name, 'Rocket A');

      // An empty name clears the label but keeps the record.
      registry.setName('ecceb7e8', '   ');
      expect(registry.nameFor('ecceb7e8'), isNull);
      expect(registry.recordFor('ecceb7e8'), isNotNull);
      await registry.flush();
      expect((await store.load()).records['ecceb7e8']?.name, isNull);
    });

    test('name-only record (naming an unheard uid) is kept', () async {
      final dir = await Directory.systemTemp.createTemp('trackerreg');
      addTearDown(() => dir.delete(recursive: true));
      final registry = TrackerRegistry(store: _tempStore(dir));
      addTearDown(registry.dispose);
      await Future<void>.delayed(const Duration(milliseconds: 10));

      registry.setName('11223344', 'Charlie');
      final record = registry.recordFor('11223344')!;
      expect(record.name, 'Charlie');
      expect(record.lastSeen, isNull);
      // Clearing a name for an unknown uid creates no record.
      expect(registry.recordFor('99999999'), isNull);
      registry.setName('99999999', '');
      expect(registry.recordFor('99999999'), isNull);
    });

    test('positions and lastSeen survive a restart (persistence)',
        () async {
      final dir = await Directory.systemTemp.createTemp('trackerreg');
      addTearDown(() => dir.delete(recursive: true));
      final store = _tempStore(dir);
      final first = TrackerRegistry(store: store);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      first.observeFix('ecceb7e8',
          _fix(hasFix: true, lat: -37.5553827, lon: 175.2427935, alt: 123));
      first.observeSeen('ecceb7e8', channel: 7);
      await first.flush();
      first.dispose();

      final second = TrackerRegistry(store: store);
      addTearDown(second.dispose);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      final record = second.recordFor('ecceb7e8')!;
      expect(record.lastLatitude, -37.5553827);
      expect(record.lastLongitude, 175.2427935);
      expect(record.lastAltitude, 123);
      expect(record.channel, 7);
      expect(record.lastSeen, isNotNull);
      expect(second.fallbackRecord()!.uid, 'ecceb7e8');
    });
  });
}
