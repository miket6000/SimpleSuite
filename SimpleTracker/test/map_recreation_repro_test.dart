import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
// Tile (the per-tile render widget) isn't exported by flutter_map's public
// API; import it directly to inspect tile visibility.
import 'package:flutter_map/src/layer/tile_layer/tile.dart';
import 'package:gps_tracker/widgets/live_map_widget.dart';

import 'map_test_helpers.dart';

/// Regression tests for the "map blank after recreation until the user
/// changes zoom" bug (found on the Samsung A34).
///
/// Root cause: the TileLayer used to be created with a fallback
/// NetworkTileProvider while the CachedTileProvider future was pending.
/// flutter_map 6 binds tiles to the provider they were created with and
/// does NOT reload when the provider changes — so any tile that failed on
/// the fallback was never retried, leaving the map blank until a zoom
/// change created fresh tiles. The widget now only builds FlutterMap once
/// the final provider is ready, and retries failed tile loads.

LiveMapWidget _widget({double? latitude, provider}) => LiveMapWidget(
      latitude: latitude,
      longitude: latitude,
      tileProviderOverride: provider ?? SolidTileProvider(),
    );

void _setView(WidgetTester tester) {
  // 800x600 logical px: a fixed, deterministic tile grid.
  tester.view.physicalSize = const Size(800, 600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
}

void main() {
  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
  });

  testWidgets('fresh: all tiles render', (tester) async {
    _setView(tester);
    await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: _widget(latitude: 0))));
    await settleMap(tester);

    final (loaded, total) = tileStats(tester);
    expect(total, greaterThan(0), reason: 'tiles should exist');
    expect(loaded, total, reason: 'all $total tiles visible, $loaded loaded');
  });

  testWidgets('placeholder round-trip (telemetry drop + return): tiles render',
      (tester) async {
    _setView(tester);
    // First frame: no fix -> the no-fix fallback branch.
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: _widget(latitude: null))),
    );
    await settleMap(tester);
    // The no-fix fallback still renders a map now, so tiles exist from the
    // start; what matters is that everything keeps rendering below.
    final (l0, t0) = tileStats(tester);
    expect(t0, greaterThan(0));

    // Fix arrives: the map subtree stays, camera auto-centres to the fix.
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: _widget(latitude: 0))),
    );
    await settleMap(tester);

    final (loaded, total) = tileStats(tester);
    expect(total, greaterThan(0));
    expect(loaded, total, reason: 'all $total tiles visible, $loaded loaded');
  });

  testWidgets('full remount (fresh State): tiles render', (tester) async {
    _setView(tester);
    await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: _widget(latitude: 0))));
    await settleMap(tester);
    final (l0, t0) = tileStats(tester);
    expect(l0, t0);

    // Tear the whole subtree down and build it again from a fresh State,
    // as happens when the MapScreen tab page is disposed and reinserted.
    await tester.pumpWidget(const SizedBox.shrink());
    await settleMap(tester);
    await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: _widget(latitude: 0))));
    await settleMap(tester);

    final (loaded, total) = tileStats(tester);
    expect(total, greaterThan(0));
    expect(loaded, total,
        reason: 'after remount, all $total tiles visible? ($loaded loaded)');
  });

  testWidgets('failed tile loads are retried and eventually render',
      (tester) async {
    _setView(tester);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: _widget(latitude: 0, provider: FlakyTileProvider()),
        ),
      ),
    );
    // First load attempt fails on every tile.
    await tester.pump();
    await settleMap(tester);
    final (l0, t0) = tileStats(tester);
    expect(t0, greaterThan(0));
    expect(l0, 0, reason: 'first load must fail');

    // Advance past the 3 s retry delay; the retry succeeds.
    await tester.pump(const Duration(seconds: 4));
    await settleMap(tester);

    final (loaded, total) = tileStats(tester);
    expect(total, greaterThan(0));
    expect(loaded, total,
        reason: 'after retry, all $total tiles visible ($loaded loaded)');
  });
}
