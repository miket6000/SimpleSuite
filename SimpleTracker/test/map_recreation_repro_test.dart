import 'dart:async';
import 'dart:convert' show base64;
import 'dart:typed_data';
import 'dart:ui' as ui show Codec, ImmutableBuffer;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
// Tile (the per-tile render widget) isn't exported by flutter_map's public
// API; import it directly to inspect tile visibility.
import 'package:flutter_map/src/layer/tile_layer/tile.dart';
import 'package:gps_tracker/widgets/live_map_widget.dart';
import 'package:latlong2/latlong.dart';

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

// 64x64 solid red PNG.
final Uint8List _redPng =
    base64.decode('iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAIAAAAlC+aJAAAAb0lEQVR'
        '4nO3PAQkAAAyEwO9feoshgnABdLep8QUNyPEFDcjxBQ3I8QUNyPEFDcjxBQ3I8QUNyPE'
        'FDcjxBQ3I8QUNyPEFDcjxBQ3I8QUNyPEFDcjxBQ3I8QUNyPEFDcjxBQ3I8QUNyPEFDcj'
        'xBQ3IPanc8OLDQitxAAAAAElFTkSuQmCC');

/// Serves a deterministic solid red tile image, no network needed.
class SolidTileProvider extends TileProvider {
  @override
  ImageProvider getImage(TileCoordinates coordinates, TileLayer options) =>
      _SolidImage();

  @override
  void dispose() {}
}

class _SolidImage extends ImageProvider<_SolidImage> {
  @override
  Future<_SolidImage> obtainKey(ImageConfiguration configuration) =>
      Future.value(this);

  @override
  ImageStreamCompleter loadImage(
    _SolidImage key,
    ImageDecoderCallback decode,
  ) {
    return MultiFrameImageStreamCompleter(
      codec: _makeCodec(decode),
      scale: 1,
      debugLabel: 'solid-tile',
    );
  }
}

Future<ui.Codec> _makeCodec(ImageDecoderCallback decode) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(_redPng);
  return decode(buffer);
}

/// Fails the FIRST load of every tile, then succeeds on retries — to
/// exercise the failed-tile retry path in LiveMapWidget's errorTileCallback.
class FlakyTileProvider extends TileProvider {
  @override
  ImageProvider getImage(TileCoordinates coordinates, TileLayer options) =>
      _FlakyImage();

  @override
  void dispose() {}
}

class _FlakyFailure implements Exception {
  const _FlakyFailure();
  @override
  String toString() => 'FlakyFailure (first tile load always fails)';
}

class _FlakyImage extends ImageProvider<_FlakyImage> {
  bool _failedOnce = false;

  @override
  Future<_FlakyImage> obtainKey(ImageConfiguration configuration) =>
      Future.value(this);

  @override
  ImageStreamCompleter loadImage(
    _FlakyImage key,
    ImageDecoderCallback decode,
  ) {
    if (!_failedOnce) {
      _failedOnce = true;
      // Error the stream asynchronously so the error goes through the
      // normal ImageStreamListener error path.
      return MultiFrameImageStreamCompleter(
        codec: Future<ui.Codec>.error(const _FlakyFailure()),
        scale: 1,
        debugLabel: 'flaky-tile',
      );
    }
    return MultiFrameImageStreamCompleter(
      codec: _makeCodec(decode),
      scale: 1,
      debugLabel: 'flaky-tile',
    );
  }
}

(int loaded, int total) _tileStats(WidgetTester tester) {
  final tiles = tester.widgetList<Tile>(find.byType(Tile)).toList();
  var loaded = 0;
  for (final t in tiles) {
    final img = t.tileImage;
    final anim = img.animation;
    final visible = img.imageInfo != null &&
        !img.loadError &&
        (anim == null || anim.value >= 1.0);
    if (visible) loaded++;
  }
  return (loaded, tiles.length);
}

/// Lets real async work (image decoding happens on the engine, outside
/// fake async) finish, then pumps frames so image completers are delivered
/// and the fade-in animation runs to completion.
Future<void> _settle(WidgetTester tester) async {
  await tester
      .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
  await tester.pump();
  await tester.pumpAndSettle();
}

LiveMapWidget _widget({double? latitude, TileProvider? provider}) =>
    LiveMapWidget(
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
    await tester
        .pumpWidget(MaterialApp(home: Scaffold(body: _widget(latitude: 0))));
    await _settle(tester);

    final (loaded, total) = _tileStats(tester);
    expect(total, greaterThan(0), reason: 'tiles should exist');
    expect(loaded, total, reason: 'all $total tiles visible, $loaded loaded');
  });

  testWidgets('placeholder round-trip (telemetry drop + return): tiles render',
      (tester) async {
    _setView(tester);
    // First frame: no fix -> LiveMapWidget's early-return placeholder.
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: _widget(latitude: null))),
    );
    await _settle(tester);
    expect(find.byType(Tile), findsNothing);

    // Fix arrives: the whole map subtree is built fresh.
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: _widget(latitude: 0))),
    );
    await _settle(tester);

    final (loaded, total) = _tileStats(tester);
    expect(total, greaterThan(0));
    expect(loaded, total, reason: 'all $total tiles visible, $loaded loaded');
  });

  testWidgets('full remount (fresh State): tiles render', (tester) async {
    _setView(tester);
    await tester
        .pumpWidget(MaterialApp(home: Scaffold(body: _widget(latitude: 0))));
    await _settle(tester);
    final (l0, t0) = _tileStats(tester);
    expect(l0, t0);

    // Tear the whole subtree down and build it again from a fresh State,
    // as happens when the MapScreen tab page is disposed and reinserted.
    await tester.pumpWidget(const SizedBox.shrink());
    await _settle(tester);
    await tester
        .pumpWidget(MaterialApp(home: Scaffold(body: _widget(latitude: 0))));
    await _settle(tester);

    final (loaded, total) = _tileStats(tester);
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
    await _settle(tester);
    final (l0, t0) = _tileStats(tester);
    expect(t0, greaterThan(0));
    expect(l0, 0, reason: 'first load must fail');

    // Advance past the 3 s retry delay; the retry succeeds.
    await tester.pump(const Duration(seconds: 4));
    await _settle(tester);

    final (loaded, total) = _tileStats(tester);
    expect(total, greaterThan(0));
    expect(loaded, total,
        reason: 'after retry, all $total tiles visible ($loaded loaded)');
  });
}
