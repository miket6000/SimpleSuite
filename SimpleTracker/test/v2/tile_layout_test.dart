import 'package:flutter_test/flutter_test.dart';
import 'package:gps_tracker/ui/tile_catalog.dart';
import 'package:gps_tracker/ui/tile_layout.dart';

/// Port of the Java TileLayoutTest (9 scenarios).
void main() {
  test('default layout is three columns of single tiles', () {
    final l = TileLayout.defaultLayout();
    expect(l.columns, 3);
    // the default layout carries exactly the Java-parity tiles; the
    // status-bar-recovery tiles are palette-only
    expect(l.placements, hasLength(TileCatalog.keysInDefaultOrder().length));
    expect(TileCatalog.all.length, greaterThan(l.placements.length));
    for (final p in l.placements) {
      expect(p.colSpan, 1);
      expect(p.rowSpan, 1);
      expect(p.col, lessThan(3));
    }
    // row-major: fix,0,0 satellites,1,0 ...
    expect(l.find('fix'), const TilePlacement('fix', 0, 0, 1, 1));
    expect(l.find('satellites'), const TilePlacement('satellites', 1, 0, 1, 1));
    // palette-only tiles are NOT in the default layout
    expect(l.find('local_fix'), isNull);
    expect(l.find('connection'), isNull);
  });

  test('put rejects overlaps and out-of-bounds', () {
    final l = TileLayout(2, const [TilePlacement('fix', 0, 0, 1, 1)]);
    expect(l.put('rssi', 0, 0, 1, 1), isFalse, reason: 'occupied');
    expect(l.put('rssi', -1, 0, 1, 1), isFalse, reason: 'negative col');
    expect(l.put('rssi', 2, 0, 1, 1), isFalse, reason: 'past columns');
    expect(l.put('rssi', 0, -1, 1, 1), isFalse, reason: 'negative row');
    expect(l.put('rssi', 0, 0, 3, 1), isFalse, reason: 'spans past columns');
    expect(l.put('rssi', 1, 0, 1, 1), isTrue);
  });

  test('put moves an existing tile instead of duplicating', () {
    final l = TileLayout(2, const [TilePlacement('fix', 0, 0, 1, 1)]);
    expect(l.put('fix', 1, 1, 1, 1), isTrue);
    expect(l.placements, hasLength(1));
    expect(l.find('fix'), const TilePlacement('fix', 1, 1, 1, 1));
  });

  test('isFree ignores the mover', () {
    final l = TileLayout(2, const [TilePlacement('fix', 0, 0, 1, 1)]);
    expect(l.isFree(0, 0, 1, 1, 'fix'), isTrue);
    expect(l.isFree(0, 0, 1, 1, 'rssi'), isFalse);
  });

  test('remove works', () {
    final l = TileLayout(2, const [TilePlacement('fix', 0, 0, 1, 1)]);
    expect(l.remove('fix'), isTrue);
    expect(l.placements, isEmpty);
    expect(l.remove('fix'), isFalse);
  });

  test('firstFree scans row-major and can use a fresh row', () {
    final l = TileLayout.defaultLayout(); // 12 tiles, 3 cols, 4 rows
    final spot = l.firstFree(1, 1)!;
    // 12 tiles fill rows 0..3 exactly; next free is row 4, col 0
    expect(spot, [0, 4]);
    // full width row: fill 2 cols then jump
    final small = TileLayout(2, const [
      TilePlacement('fix', 0, 0, 1, 1),
      TilePlacement('rssi', 1, 0, 1, 1),
    ]);
    expect(small.firstFree(1, 1), [0, 1]);
  });

  test('setColumns relocates or drops misfits', () {
    final l = TileLayout(3, const [
      TilePlacement('fix', 0, 0, 1, 1),
      TilePlacement('rssi', 1, 0, 1, 1),
      TilePlacement('altitude', 2, 0, 1, 1),
    ]);
    l.setColumns(2);
    expect(l.columns, 2);
    // 'altitude' at col 2 no longer fits; fix and rssi keep their spots
    expect(l.find('fix'), const TilePlacement('fix', 0, 0, 1, 1));
    expect(l.find('rssi'), const TilePlacement('rssi', 1, 0, 1, 1));
    // 'altitude' relocated to the first free spot
    expect(l.find('altitude'), const TilePlacement('altitude', 0, 1, 1, 1));
  });

  test('constructor rejects bad column counts', () {
    expect(() => TileLayout(0, const []), throwsArgumentError);
    expect(() => TileLayout(TileLayout.maxColumns + 1, const []),
        throwsArgumentError);
  });

  test('sanitize drops unknown keys and resolves overlaps', () {
    // Java TileLayoutTest.sanitizeDropsUnknownKeysAndResolvesOverlaps data
    final out = TileLayout.sanitize(99, const [
      TilePlacement('fix', 0, 0, 1, 1),
      TilePlacement('no_such_tile', 1, 0, 1, 1),
      TilePlacement('rssi', 0, 0, 1, 1), // overlaps fix → dropped
      TilePlacement('rssi', -5, -5, 0, 0), // clamped to 0,0 → still overlaps
      TilePlacement('altitude', 12, 1, 50, 50), // clamped col/span
    ]);
    expect(out.columns, 8, reason: 'MAX_COLUMNS cap');
    expect(out.placements, hasLength(2));
    expect(out.find('fix'), isNotNull);
    final alt = out.find('altitude')!;
    expect(alt.col, 7, reason: 'clamped to columns-1');
    expect(alt.colSpan, 1, reason: 'span clamped to fit');
    expect(alt.rowSpan, 8, reason: 'rowSpan capped at MAX_COLUMNS');
  });
}
