import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gps_tracker/ui/tile_layout.dart';
import 'package:gps_tracker/ui/tile_layout_store.dart';

/// Port of the Java TileLayoutStoreTest (6 scenarios) against temp files.
File tempFile(Directory dir) =>
    File('${dir.path}${Platform.pathSeparator}layout.properties');

void main() {
  late Directory dir;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('tilestore_test');
  });
  tearDown(() {
    dir.deleteSync(recursive: true);
  });

  TileLayoutStore storeIn(Directory d) =>
      TileLayoutStore(fileFactory: () async => tempFile(d));

  test('round-trips through disk', () async {
    final store = storeIn(dir);
    final layout = TileLayout.defaultLayout();
    await store.save(layout);
    final loaded = await store.loadOrDefault();
    expect(loaded, layout);
  });

  test('missing file yields default layout', () async {
    final loaded = await storeIn(dir).loadOrDefault();
    expect(loaded, TileLayout.defaultLayout());
  });

  test('malformed content yields default layout', () async {
    final f = tempFile(dir);
    // Java test data: columns=not-a-number + a 1-field tile line
    await f.writeAsString('columns=not-a-number\ntile=fix');
    final loaded = await storeIn(dir).loadOrDefault();
    expect(loaded, TileLayout.defaultLayout());
  });

  test('well-formed empty layout is honored', () async {
    final store = storeIn(dir);
    await store.save(TileLayout(5, const []));
    final loaded = await store.loadOrDefault();
    expect(loaded.columns, 5);
    expect(loaded.placements, isEmpty);
  });

  test('sanitize on load drops unknown and overlapping entries', () async {
    final f = tempFile(dir);
    await f.writeAsString('columns=5\n'
        'tile=fix,0,0,1,1\n'
        'tile=bogus,4,4,1,1\n'
        'tile=rssi,0,0,1,1\n');
    final loaded = await storeIn(dir).loadOrDefault();
    expect(loaded.columns, 5);
    expect(loaded.placements, hasLength(1));
    expect(loaded.find('fix'), isNotNull);
    expect(loaded.find('bogus'), isNull);
    expect(loaded.find('rssi'), isNull, reason: 'overlapped fix, dropped');
  });

  test('malformed lines yield default layout', () async {
    final f = tempFile(dir);
    // "tile=rssi" and the 4-field tile line are malformed → whole file
    // unusable (Java test data)
    await f.writeAsString('# comment\ncolumns=2\nnot-a-tile-line\n'
        'tile=rssi\ntile=fix,0,0,1\ntile=fix,0,0,1,1\n');
    final loaded = await storeIn(dir).loadOrDefault();
    expect(loaded, TileLayout.defaultLayout());
  });
}
