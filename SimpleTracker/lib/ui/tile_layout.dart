import 'tile_catalog.dart';

/// One tile placement: catalog key, grid position and span.
final class TilePlacement {
  final String key;
  final int col;
  final int row;
  final int colSpan;
  final int rowSpan;

  const TilePlacement(this.key, this.col, this.row, this.colSpan, this.rowSpan);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TilePlacement &&
          other.key == key &&
          other.col == col &&
          other.row == row &&
          other.colSpan == colSpan &&
          other.rowSpan == rowSpan;

  @override
  int get hashCode => Object.hash(key, col, row, colSpan, rowSpan);

  @override
  String toString() => 'TilePlacement($key, $col, $row, $colSpan, $rowSpan)';
}

/// Pure model of the Overview tile-grid layout (no widgets, unit-testable).
/// A layout is a column count plus a set of non-overlapping placements; any
/// grid position may be used or left blank, and rows grow downwards as
/// needed.
///
/// Port of SimpleTrackerJava `desktop/.../ui/TileLayout.java`.
class TileLayout {
  static const int maxColumns = 8;

  int columns;
  final List<TilePlacement> _placements;

  TileLayout(int columns, List<TilePlacement> placements)
      : columns = columns,
        _placements = List.of(placements) {
    if (columns < 1 || columns > maxColumns) {
      throw ArgumentError('columns must be 1..$maxColumns, got $columns');
    }
  }

  /// The historical 3-column layout with every tile at 1x1.
  static TileLayout defaultLayout() {
    final keys = TileCatalog.keysInDefaultOrder();
    final ps = <TilePlacement>[
      for (var i = 0; i < keys.length; i++)
        TilePlacement(keys[i], i % 3, i ~/ 3, 1, 1),
    ];
    return TileLayout(3, ps);
  }

  List<TilePlacement> get placements => List.unmodifiable(_placements);

  /// Number of rows occupied (max bottom edge); empty layout -> 0.
  int rows() {
    var max = 0;
    for (final p in _placements) {
      if (p.row + p.rowSpan > max) max = p.row + p.rowSpan;
    }
    return max;
  }

  TilePlacement? find(String key) {
    for (final p in _placements) {
      if (p.key == key) return p;
    }
    return null;
  }

  /// True when the rectangle (col, row, colSpan, rowSpan) lies inside the
  /// grid and does not overlap any placement other than [ignoreKey].
  bool isFree(int col, int row, int colSpan, int rowSpan, String? ignoreKey) {
    if (col < 0 ||
        row < 0 ||
        colSpan < 1 ||
        rowSpan < 1 ||
        col + colSpan > columns) {
      return false;
    }
    for (final p in _placements) {
      if (p.key == ignoreKey) continue;
      if (col < p.col + p.colSpan &&
          p.col < col + colSpan &&
          row < p.row + p.rowSpan &&
          p.row < row + rowSpan) {
        return false;
      }
    }
    return true;
  }

  /// Insert or move a tile so it occupies (col, row, colSpan, rowSpan).
  /// Returns false (no change) when the spot is not free.
  bool put(String key, int col, int row, int colSpan, int rowSpan) {
    if (!isFree(col, row, colSpan, rowSpan, key)) {
      return false;
    }
    remove(key);
    _placements.add(TilePlacement(key, col, row, colSpan, rowSpan));
    return true;
  }

  bool remove(String key) {
    final lenBefore = _placements.length;
    _placements.removeWhere((p) => p.key == key);
    return _placements.length != lenBefore;
  }

  /// Row-major scan for the first free w x h rectangle (may use a fresh
  /// row). Returns [col, row] or null.
  List<int>? firstFree(int colSpan, int rowSpan) {
    for (var row = 0; row <= rows(); row++) {
      for (var col = 0; col + colSpan <= columns; col++) {
        if (isFree(col, row, colSpan, rowSpan, null)) {
          return [col, row];
        }
      }
    }
    return null;
  }

  /// Change the column count. Placements that no longer fit are relocated
  /// to the first free spot of the same span; if none exists they are
  /// dropped (the user can re-add them from the palette).
  void setColumns(int newColumns) {
    if (newColumns < 1 ||
        newColumns > maxColumns ||
        newColumns == columns) {
      return;
    }
    final old = List<TilePlacement>.of(_placements);
    columns = newColumns;
    _placements.clear();
    for (final p in old) {
      final colSpan = p.colSpan < columns ? p.colSpan : columns;
      if (isFree(p.col, p.row, colSpan, p.rowSpan, null)) {
        _placements.add(TilePlacement(p.key, p.col, p.row, colSpan, p.rowSpan));
        continue;
      }
      final spot = firstFree(colSpan, p.rowSpan);
      if (spot != null) {
        _placements.add(
            TilePlacement(p.key, spot[0], spot[1], colSpan, p.rowSpan));
      }
    }
  }

  /// Coerce arbitrary (e.g. loaded or corrupted) data into a valid layout:
  /// unknown keys dropped, coordinates clamped, spans clamped, overlaps
  /// resolved first-wins.
  static TileLayout sanitize(int columns, List<TilePlacement> raw) {
    final cols = columns.clamp(1, maxColumns);
    final out = TileLayout(cols, const []);
    for (final p in raw) {
      if (!TileCatalog.containsKey(p.key)) {
        continue;
      }
      final col = p.col.clamp(0, cols - 1);
      final row = p.row < 0 ? 0 : p.row;
      final colSpan = p.colSpan.clamp(1, cols - col);
      final rowSpan = p.rowSpan.clamp(1, maxColumns);
      if (out.isFree(col, row, colSpan, rowSpan, null)) {
        out._placements.add(TilePlacement(p.key, col, row, colSpan, rowSpan));
      }
    }
    return out;
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TileLayout &&
          other.columns == columns &&
          _listEq(other._placements, _placements);

  static bool _listEq(List<TilePlacement> a, List<TilePlacement> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(columns, Object.hashAll(_placements));

  @override
  String toString() =>
      'TileLayout{columns=$columns, placements=$_placements}';
}
