import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui show Codec, ImmutableBuffer;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
// Tile (the per-tile render widget) isn't exported by flutter_map's public
// API; import it directly to inspect tile visibility.
import 'package:flutter_map/src/layer/tile_layer/tile.dart';

// 64x64 solid red PNG.
final Uint8List kRedPng =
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
    Future<ui.Codec> makeCodec() async {
      final buffer = await ui.ImmutableBuffer.fromUint8List(kRedPng);
      return decode(buffer);
    }

    return MultiFrameImageStreamCompleter(
      codec: makeCodec(),
      scale: 1,
      debugLabel: 'solid-tile',
    );
  }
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

class FlakyFailure implements Exception {
  const FlakyFailure();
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
    Future<ui.Codec> makeCodec() async {
      final buffer = await ui.ImmutableBuffer.fromUint8List(kRedPng);
      return decode(buffer);
    }

    if (!_failedOnce) {
      _failedOnce = true;
      // Error the stream asynchronously so the error goes through the
      // normal ImageStreamListener error path.
      return MultiFrameImageStreamCompleter(
        codec: Future<ui.Codec>.error(const FlakyFailure()),
        scale: 1,
        debugLabel: 'flaky-tile',
      );
    }
    return MultiFrameImageStreamCompleter(
      codec: makeCodec(),
      scale: 1,
      debugLabel: 'flaky-tile',
    );
  }
}

(int loaded, int total) tileStats(WidgetTester tester) {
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
Future<void> settleMap(WidgetTester tester) async {
  await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)));
  await tester.pump();
  await tester.pumpAndSettle();
}
