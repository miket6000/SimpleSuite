import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gps_tracker/models/app_state.dart';
import 'package:gps_tracker/models/gps_fix.dart';
import 'package:gps_tracker/models/telemetry_model.dart';
import 'package:gps_tracker/providers/tile_unit_store.dart';
import 'package:gps_tracker/ui/tile_catalog.dart';
import 'package:gps_tracker/ui/tile_drag_recognizer.dart';

/// Unit tests for the per-tile unit feature: the catalog's unit
/// alternatives and conversions, the tile-unit preference store, and
/// (widget-level) the long-press menu gesture contract.

TileSnapshot snapshot({TelemetryModel? telemetry, GpsFix? remoteFix}) =>
    TileSnapshot(
      connected: true,
      telemetry: telemetry,
      remoteFix: remoteFix,
      lastPacketAge: null,
      remoteOnline: true,
      state: TrackerState.listening,
      groundStationUid: 'gs',
      selectedRemoteUid: 'remote',
    );

TelemetryModel telemetry({
  double? altitude,
  double? distance,
  double? verticalVelocity,
  double? bearing,
  double? altitudeAgl,
}) =>
    TelemetryModel(
      remoteId: null,
      localFix: null,
      remoteFix: null,
      distance: distance,
      verticalVelocity: verticalVelocity,
      bearing: bearing,
      elevation: null,
      rssi: -78,
      altitudeAgl: altitudeAgl,
    );

GpsFix fix({double? altitude, double? latitude, double? longitude}) => GpsFix(
      hasFix: true,
      timestamp: null,
      latitude: latitude,
      longitude: longitude,
      altitude: altitude,
      numSatellites: 9,
    );

void main() {
  group('tile catalog unit alternatives', () {
    test('altitude converts metres to feet', () {
      final alt = TileCatalog.byKey('altitude')!;
      final ctx = snapshot(remoteFix: fix(altitude: 100));
      expect(alt.valueFor(ctx, null), '100.0');
      expect(alt.unitFor(ctx, null), 'm');
      expect(alt.valueFor(ctx, 'ft'), (100 * 3.28084).toStringAsFixed(0));
      expect(alt.unitFor(ctx, 'ft'), 'ft');
    });

    test('altitude falls back to the default for a stale stored id', () {
      final alt = TileCatalog.byKey('altitude')!;
      final ctx = snapshot(remoteFix: fix(altitude: 100));
      expect(alt.valueFor(ctx, 'furlongs'), '100.0');
      expect(alt.unitFor(ctx, 'furlongs'), 'm');
    });

    test('distance offers m/ft/km/mi', () {
      final dist = TileCatalog.byKey('distance')!;
      final ctx = snapshot(telemetry: telemetry(distance: 1609.344));
      expect(dist.valueFor(ctx, 'm'), '1609');
      expect(dist.valueFor(ctx, 'ft'), '5280');
      expect(dist.valueFor(ctx, 'km'), '1.61');
      expect(dist.valueFor(ctx, 'mi'), '1.00');
      expect(dist.unitFor(ctx, 'mi'), 'mi');
    });

    test('vertical velocity converts to ft/s', () {
      final vv = TileCatalog.byKey('vertical_velocity')!;
      final ctx = snapshot(telemetry: telemetry(verticalVelocity: 10));
      expect(vv.valueFor(ctx, 'ft/s'), (10 * 3.28084).toStringAsFixed(1));
      expect(vv.unitFor(ctx, 'ft/s'), 'ft/s');
    });

    test('missing data renders the dash and hides the unit', () {
      final alt = TileCatalog.byKey('altitude')!;
      final ctx = snapshot(remoteFix: fix(altitude: null));
      expect(alt.valueFor(ctx, 'ft'), '—');
      expect(TileCatalog.isNoData(alt.valueFor(ctx, 'ft')), isTrue);
    });

    test('lat/lon hemisphere survives unit selection plumbing', () {
      final lat = TileCatalog.byKey('latitude')!;
      final ctx = snapshot(remoteFix: fix(latitude: -38.12345, longitude: 5));
      expect(lat.valueFor(ctx, null), '38.12345');
      expect(lat.unitFor(ctx, null), '° S');
      expect(lat.units, isEmpty); // no unit menu for coordinates
    });

    test('tiles without alternatives have an empty units list', () {
      expect(TileCatalog.byKey('bearing')!.units, isEmpty);
      expect(TileCatalog.byKey('rssi')!.units, isEmpty);
    });

    test('AGL altitude converts metres to feet', () {
      final agl = TileCatalog.byKey('altitude_agl')!;
      final ctx = snapshot(telemetry: telemetry(altitudeAgl: 250));
      expect(agl.valueFor(ctx, null), '250.0');
      expect(agl.unitFor(ctx, null), 'm');
      expect(agl.valueFor(ctx, 'ft'), (250 * 3.28084).toStringAsFixed(0));
      expect(agl.unitFor(ctx, 'ft'), 'ft');
    });

    test('AGL altitude renders the dash without data', () {
      final agl = TileCatalog.byKey('altitude_agl')!;
      final ctx = snapshot(telemetry: telemetry(altitudeAgl: null));
      expect(agl.valueFor(ctx, 'ft'), '—');
      expect(TileCatalog.isNoData(agl.valueFor(ctx, 'ft')), isTrue);
    });

    test('compass bearing renders the 16-point label, no unit', () {
      final cb = TileCatalog.byKey('compass_bearing')!;
      expect(cb.units, isEmpty);
      expect(cb.unit, isNull);
      expect(
          cb.value(snapshot(telemetry: telemetry(bearing: 0))), 'N');
      expect(
          cb.value(snapshot(telemetry: telemetry(bearing: 25))), 'NNE');
      expect(
          cb.value(snapshot(telemetry: telemetry(bearing: 90))), 'E');
      expect(
          cb.value(snapshot(telemetry: telemetry(bearing: 185))), 'S');
      expect(
          cb.value(snapshot(telemetry: telemetry(bearing: 359.9))), 'N');
    });

    test('compass bearing renders the dash without a bearing', () {
      final cb = TileCatalog.byKey('compass_bearing')!;
      expect(cb.value(snapshot(telemetry: telemetry(bearing: null))), '—');
    });
  });

  group('tile unit store', () {
    late Directory dir;
    late File file;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('tile-units-test');
      file = File('${dir.path}/tile-units.properties');
    });

    tearDown(() async {
      await dir.delete(recursive: true);
    });

    test('round-trips the mapping and survives reload', () async {
      final store = TileUnitStore(fileFactory: () async => file);
      await store.save({'altitude': 'ft', 'distance': 'km'});
      final loaded = await store.load();
      expect(loaded, {'altitude': 'ft', 'distance': 'km'});
    });

    test('malformed lines are skipped, comments ignored', () {
      final parsed = TileUnitStore.parse(
          '# SimpleTracker overview tile units\naltitude=ft\nno-separator\n\n=empty-key\nrssi=dbm\n');
      expect(parsed, {'altitude': 'ft', 'rssi': 'dbm'});
    });

    test('load of a missing file is an empty map', () async {
      final store = TileUnitStore(fileFactory: () async => file);
      expect(await store.load(), isEmpty);
    });
  });

  group('long-press unit menu gesture', () {
    // The recognizer is the shared tile gesture: the menu must only be
    // armed in menu mode (non-edit) and never disturb the edit-mode
    // hold-to-drag or the scroll-vs-tap contract.
    Widget host({
      required bool holdOpensMenu,
      required void Function(Offset) onHold,
      required void Function(DragStartDetails) onDragStart,
    }) {
      return RawGestureDetectorForTest(
        holdOpensMenu: holdOpensMenu,
        onHold: onHold,
        onDragStart: onDragStart,
      );
    }

    testWidgets('hold (non-edit) fires onHold at 450 ms', (tester) async {
      var held = false;
      var dragStarted = false;
      await tester.pumpWidget(host(
        holdOpensMenu: true,
        onHold: (_) => held = true,
        onDragStart: (_) => dragStarted = true,
      ));

      final gesture = await tester.startGesture(const Offset(100, 100));
      await tester.pump(const Duration(milliseconds: 200));
      expect(held, isFalse); // before the long-press cadence
      await tester.pump(const Duration(milliseconds: 400));
      expect(held, isTrue);
      expect(dragStarted, isFalse); // menu mode never picks the tile up
      await gesture.up();
      await tester.pump();
    });

    testWidgets('quick tap (non-edit) fires no menu and no drag',
        (tester) async {
      var held = false;
      var dragStarted = false;
      await tester.pumpWidget(host(
        holdOpensMenu: true,
        onHold: (_) => held = true,
        onDragStart: (_) => dragStarted = true,
      ));

      final gesture = await tester.startGesture(const Offset(100, 100));
      await tester.pump(const Duration(milliseconds: 100));
      await gesture.up();
      await tester.pump();
      expect(held, isFalse);
      expect(dragStarted, isFalse);
    });

    testWidgets('edit mode: hold claims the drag, never the menu',
        (tester) async {
      var held = false;
      var dragStarted = false;
      await tester.pumpWidget(host(
        holdOpensMenu: false,
        onHold: (_) => held = true,
        onDragStart: (_) => dragStarted = true,
      ));

      final gesture = await tester.startGesture(const Offset(100, 100));
      await tester.pump(const Duration(milliseconds: 300));
      await gesture.up();
      await tester.pump();
      expect(held, isFalse);
      expect(dragStarted, isTrue); // the 220 ms edit-mode pick-up
    });

    testWidgets('movement before the hold rejects: no menu, no drag',
        (tester) async {
      var held = false;
      var dragStarted = false;
      await tester.pumpWidget(host(
        holdOpensMenu: true,
        onHold: (_) => held = true,
        onDragStart: (_) => dragStarted = true,
      ));

      final gesture = await tester.startGesture(const Offset(100, 100));
      await tester.pump(const Duration(milliseconds: 100));
      // far past the slop: a flick-scroll, the recognizer must reject
      await gesture.moveBy(const Offset(0, 80));
      await tester.pump(const Duration(milliseconds: 600));
      await gesture.up();
      await tester.pump();
      expect(held, isFalse);
      expect(dragStarted, isFalse);
    });
  });
}

/// Minimal host attaching the real [TileDragGestureRecognizer] the same
/// way TileGridView's detector does (initializer-assigned fields).
class RawGestureDetectorForTest extends StatelessWidget {
  final bool holdOpensMenu;
  final void Function(Offset) onHold;
  final void Function(DragStartDetails) onDragStart;

  const RawGestureDetectorForTest({
    super.key,
    required this.holdOpensMenu,
    required this.onHold,
    required this.onDragStart,
  });

  @override
  Widget build(BuildContext context) {
    return RawGestureDetector(
      behavior: HitTestBehavior.opaque,
      gestures: <Type, GestureRecognizerFactory>{
        TileDragGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<TileDragGestureRecognizer>(
          () => TileDragGestureRecognizer(
            localFromGlobal: (global) => global,
          ),
          (instance) {
            instance.holdOpensMenu = holdOpensMenu;
            instance.onHold = holdOpensMenu ? onHold : null;
            instance.onDragStart = onDragStart;
          },
        ),
      },
      child: const SizedBox(width: 200, height: 200),
    );
  }
}
