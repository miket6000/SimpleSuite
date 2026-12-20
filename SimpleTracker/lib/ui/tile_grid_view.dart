import 'dart:math' show min, sqrt;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'tile_catalog.dart';
import 'menu_sheet.dart';
import 'tile_drag_recognizer.dart';
import 'tile_layout.dart';

/// Editable grid of telemetry tiles. Every grid position is a fixed
/// cellW x cellH slot plus GAP spacing; tiles occupy colSpan x rowSpan
/// slots and any position may be used or left blank. In edit mode tiles can
/// be dragged to new cells, resized via a bottom-right handle, added from
/// the catalog and removed via their corner button (or X/Delete on the
/// selected tile); empty cells show dashed placeholders and the drop
/// rectangle is previewed live.
///
/// Flutter port of Java `TileGridView`. The layout is controlled: every
/// committed mutation is emitted through [onLayoutChanged] (which the owner
/// persists); live drag/resize feedback is internal state.
final class TileGridView extends StatefulWidget {
  static const double cellW = 210;
  static const double cellH = 110;
  static const double gap = 12;
  static const double pad = 16;
  static const int _editExtraRows = 2;

  final TileLayout layout;
  final bool editable;
  final TileSnapshot snapshot;
  final void Function(TileLayout layout)? onLayoutChanged;

  /// Layout scale (≤ 1 on phone widths): every cell size, gap, pad, tile
  /// font and the grid's own extent are multiplied by it, so the grid lays
  /// out natively at the scaled size — hit tests and drag deltas stay
  /// exact. Do NOT scale it from outside (SizedBox/Transform.scale/FittedBox
  /// squash the layout while the internal geometry still assumes natural
  /// coordinates — that broke tile taps/drags on the phone).
  final double scale;

  /// Optional page-scroll controller (the narrow/phone layout's scroll
  /// view). While a tile drag is in progress, drags near a screen edge
  /// auto-scroll this controller so off-screen tiles become reachable.
  final ScrollController? autoScrollController;

  /// The key on the scroll view that hosts this grid — its global bounds
  /// define the auto-scroll edge zones.
  final GlobalKey? autoScrollBoundsKey;

  /// The user's per-tile unit choice (tile key → unit id), owned and
  /// persisted by the screen; null = the catalog default rendering.
  final String? Function(String tileKey)? unitIdOf;

  /// Called when the user picks a unit in a tile's long-press menu.
  final void Function(String tileKey, String unitId)? onUnitChanged;

  /// Called when the user long-presses the grid's BLANK space (gaps
  /// between tiles, padding, free cells) outside edit mode. The
  /// OverviewScreen enters edit mode from it, mirroring the other
  /// long-press menus (tracker rows, tiles) instead of a dedicated
  /// button.
  final VoidCallback? onBackgroundLongPress;

  const TileGridView({
    super.key,
    required this.layout,
    required this.editable,
    required this.snapshot,
    this.scale = 1.0,
    this.autoScrollController,
    this.autoScrollBoundsKey,
    this.unitIdOf,
    this.onUnitChanged,
    this.onBackgroundLongPress,
    this.onLayoutChanged,
  });

  /// The natural (unscaled) pixel size of the grid for the given layout —
  /// used by callers that scale the grid to fit (Transform.scale) and need
  /// the pre-scale layout size. Do NOT use FittedBox for that: it is a
  /// proxy box whose hit-testing ignores the child's scale, so all tile
  /// taps/drags land in the wrong place once the grid is scaled
  /// (on-device finding).
  static Size naturalSize(
      {required TileLayout layout, required bool editable}) {
    final cols = layout.columns;
    final rows = layout.rows() + (editable ? _editExtraRows : 0);
    return Size(
      pad * 2 + cols * cellW + (cols - 1) * gap,
      pad * 2 + rows * cellH + (rows - 1) * gap,
    );
  }

  @override
  State<TileGridView> createState() => _TileGridViewState();
}

class _TileGridViewState extends State<TileGridView> {
  final FocusNode _focusNode = FocusNode();

  // drag-move state
  String? _dragKey;
  Offset _dragStartLocal = Offset.zero;
  Offset _dragTranslation = Offset.zero;
  int _pendingCol = 0;
  int _pendingRow = 0;
  bool _pendingValid = false;

  // resize state
  String? _resizeKey;
  Offset _resizeStartLocal = Offset.zero;
  int _resizeStartW = 1;
  int _resizeStartH = 1;
  int _pendingW = 1;
  int _pendingH = 1;

  // keyboard-removal selection (last pressed tile in edit mode)
  String? _selectedKey;

  // edge auto-scroll while dragging (phone layout)
  Offset? _lastPointerGlobal;
  Timer? _autoScrollTimer;

  @override
  void dispose() {
    _autoScrollTimer?.cancel();
    _focusNode.dispose();
    super.dispose();
  }

  // ------------------------------------------------------------- geometry
  // All cell geometry is multiplied by the layout scale, so the widget
  // lays out natively at its scaled size (hit tests + drag deltas exact).

  double get _s => widget.scale;
  double get _cw => TileGridView.cellW * _s;
  double get _ch => TileGridView.cellH * _s;
  double get _g => TileGridView.gap * _s;
  double get _p => TileGridView.pad * _s;

  double _x(int col) => _p + col * (_cw + _g);
  double _y(int row) => _p + row * (_ch + _g);
  double _w(int colSpan) => colSpan * _cw + (colSpan - 1) * _g;
  double _h(int rowSpan) => rowSpan * _ch + (rowSpan - 1) * _g;

  int get _gridRows =>
      widget.layout.rows() +
      (widget.editable ? TileGridView._editExtraRows : 0);

  int _clampCol(double px) =>
      ((px - _p) / (_cw + _g)).floor().clamp(0, widget.layout.columns - 1);

  int _clampRow(double py) =>
      ((py - _p) / (_ch + _g)).floor().clamp(0, _gridRows - 1);

  // ------------------------------------------------------------- mutations

  void _removeTile(String key) {
    _cancelGesture();
    if (_selectedKey == key) {
      _selectedKey = null;
    }
    final next = _copyLayout();
    next.remove(key);
    _commit(next);
  }

  void _commit(TileLayout next) {
    setState(() {});
    widget.onLayoutChanged?.call(next);
  }

  TileLayout _copyLayout() =>
      TileLayout(widget.layout.columns, widget.layout.placements);

  void _cancelGesture() {
    _dragKey = null;
    _dragTranslation = Offset.zero;
    _resizeKey = null;
    _pendingValid = false;
    _lastPointerGlobal = null;
    _autoScrollTimer?.cancel();
    _autoScrollTimer = null;
  }

  // Edge auto-scroll: while dragging, a pointer near the top/bottom of
  // the visible area scrolls the page under the finger (and the dragged
  // tile follows it), so off-screen tiles stay reachable with scroll
  // disabled by the drag itself holding the gesture arena.
  void _startAutoScroll() {
    _autoScrollTimer?.cancel();
    _autoScrollTimer = Timer.periodic(
        const Duration(milliseconds: 16), (_) => _autoScrollTick());
  }

  void _autoScrollTick() {
    final pointer = _lastPointerGlobal;
    final controller = widget.autoScrollController;
    if (pointer == null || _dragKey == null || controller == null) return;
    if (!controller.hasClients) return;
    final position = controller.position;
    final boundsKey = widget.autoScrollBoundsKey;
    if (boundsKey == null) return;
    final ctx = boundsKey.currentContext;
    if (ctx == null) return;
    final box = ctx.findRenderObject() as RenderBox;
    if (!box.attached) return;
    final top = box.localToGlobal(Offset.zero).dy;
    final bottom = top + box.size.height;
    const edgeZone = 76.0;
    const maxSpeed = 13.0;
    double delta = 0;
    if (pointer.dy < top + edgeZone) {
      final t = ((top + edgeZone - pointer.dy) / edgeZone).clamp(0.0, 1.0);
      delta = -maxSpeed * t;
    } else if (pointer.dy > bottom - edgeZone) {
      final t = ((pointer.dy - (bottom - edgeZone)) / edgeZone).clamp(0.0, 1.0);
      delta = maxSpeed * t;
    }
    if (delta == 0) return;
    final target = (position.pixels + delta)
        .clamp(position.minScrollExtent, position.maxScrollExtent);
    if (target == position.pixels) return;
    final applied = target - position.pixels;
    position.jumpTo(target);
    // the page scrolled by `applied`: shift the drag translation so the
    // tile keeps following the (stationary) finger
    setState(() {
      _dragTranslation =
          Offset(_dragTranslation.dx, _dragTranslation.dy + applied);
    });
  }

  // ------------------------------------------------------------- build

  @override
  Widget build(BuildContext context) {
    final cols = widget.layout.columns;
    final rows = _gridRows;
    final gridW = _p * 2 + cols * _cw + (cols - 1) * _g;
    final gridH = _p * 2 + rows * _ch + (rows - 1) * _g;

    final children = <Widget>[];

    // Blank-canvas long-press layer, the FIRST stack child: stack
    // children are hit-tested top-down and every tile card is opaque,
    // so tile touches never reach this — only genuinely empty grid
    // space (gaps, padding, free cells) does. Long-pressing blank space
    // enters edit mode (the old Customise button's entry point).
    children.add(Positioned.fill(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        // Not armed in edit mode — you are already editing.
        onLongPress: widget.editable ? null : widget.onBackgroundLongPress,
      ),
    ));

    // dashed placeholders for free cells (edit mode)
    if (widget.editable) {
      for (var row = 0; row < rows; row++) {
        for (var col = 0; col < cols; col++) {
          if (!_cellCovered(col, row)) {
            children.add(Positioned(
              left: _x(col),
              top: _y(row),
              width: _cw,
              height: _ch,
              child: const IgnorePointer(child: _DashedCell()),
            ));
          }
        }
      }
    }

    // tiles
    for (final tp in widget.layout.placements) {
      final spec = TileCatalog.byKey(tp.key);
      if (spec == null) continue;
      children.add(Positioned(
        left: _x(tp.col),
        top: _y(tp.row),
        width: _w(tp.colSpan),
        height: _h(tp.rowSpan),
        child: Transform.translate(
          offset: tp.key == _dragKey ? _dragTranslation : Offset.zero,
          child: _buildTile(tp, spec),
        ),
      ));
    }

    // live drop/resize highlight
    final highlight = _highlight;
    if (highlight != null) {
      children.add(Positioned(
        left: _x(highlight.col),
        top: _y(highlight.row),
        width: _w(highlight.colSpan),
        height: _h(highlight.rowSpan),
        child: IgnorePointer(
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: highlight.ok
                    ? const Color(0xFF2F7D3F)
                    : const Color(0xFF8F3B3B),
                width: 2,
              ),
              color: highlight.ok
                  ? const Color(0x332F7D3F)
                  : const Color(0x338F3B3B),
            ),
          ),
        ),
      ));
    }

    return Focus(
      focusNode: _focusNode,
      onKeyEvent: _handleKey,
      child: MouseRegion(
        cursor: widget.editable && _dragKey != null
            ? SystemMouseCursors.move
            : MouseCursor.defer,
        child: SizedBox(
          width: gridW,
          height: gridH,
          child: Stack(
            clipBehavior: Clip.none,
            children: children,
          ),
        ),
      ),
    );
  }

  /// Grid-local coordinate for a global position (live — includes the
  /// current scroll offset).
  Offset _globalToGridLocal(Offset global) {
    final box = context.findRenderObject() as RenderBox;
    return box.globalToLocal(global);
  }

  /// The resize grip and remove button sit on top of the tile card; a
  /// pointer inside them must go to their own handlers, not the drag.
  bool _overlayControlsContain(TilePlacement tp, Offset global) {
    final local = _globalToGridLocal(global);
    // the chrome widgets are laid out UNSCALED inside the scaled tile
    // (screen-fixed control sizes), so the exclusion rects match them
    final gripSize = 28.0;
    final chromeSize = 24.0;
    final gripRect = Rect.fromLTWH(
      _x(tp.col) + _w(tp.colSpan) - gripSize,
      _y(tp.row) + _h(tp.rowSpan) - gripSize,
      gripSize,
      gripSize,
    );
    final closeRect = Rect.fromLTWH(
      _x(tp.col) + _w(tp.colSpan) - chromeSize,
      _y(tp.row),
      chromeSize,
      chromeSize,
    );
    return gripRect.contains(local) || closeRect.contains(local);
  }

  bool _cellCovered(int col, int row) {
    for (final p in widget.layout.placements) {
      if (col >= p.col &&
          col < p.col + p.colSpan &&
          row >= p.row &&
          row < p.row + p.rowSpan) {
        return true;
      }
    }
    return false;
  }

  _Highlight? get _highlight {
    if (_dragKey != null) {
      final p = widget.layout.find(_dragKey!);
      if (p != null) {
        return _Highlight(
            _pendingCol, _pendingRow, p.colSpan, p.rowSpan, _pendingValid);
      }
    }
    if (_resizeKey != null) {
      final p = widget.layout.find(_resizeKey!);
      if (p != null) {
        return _Highlight(p.col, p.row, _pendingW, _pendingH, _pendingValid);
      }
    }
    return null;
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (!widget.editable || _selectedKey == null) {
      return KeyEventResult.ignored;
    }
    if (event is KeyDownEvent &&
        (event.logicalKey == LogicalKeyboardKey.keyX ||
            event.logicalKey == LogicalKeyboardKey.delete ||
            event.logicalKey == LogicalKeyboardKey.backspace)) {
      _removeTile(_selectedKey!);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  // ------------------------------------------------------------- tile gestures

  Widget _buildTile(TilePlacement tp, TileCatalog spec) {
    final selected = _selectedKey == tp.key;
    final unitId = widget.unitIdOf?.call(tp.key);
    // Hold-to-drag recognizer (mouse: immediate; touch: ~220 ms hold).
    // A plain pan recognizer loses vertical drags to the page scroll's
    // vertical recognizer in the gesture arena (on-device finding); the
    // hold-to-claim pattern gives the drag the pointer decisively and
    // lets quick flicks still scroll the page.
    return RawGestureDetector(
      behavior: HitTestBehavior.opaque,
      gestures: <Type, GestureRecognizerFactory>{
        TileDragGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<TileDragGestureRecognizer>(
          () => TileDragGestureRecognizer(
            localFromGlobal: _globalToGridLocal,
          ),
          (instance) {
            // (re)assigned on every build — RawGestureDetector reuses the
            // recognizer instance and re-runs this initializer, so the
            // callbacks must live here (constructor-captured closures go
            // stale with the first build's state).
            instance.onTap = widget.editable
                ? () {
                    setState(() => _selectedKey = tp.key);
                    // Java select() always requests focus — without it the
                    // tap-select + X/Delete keyboard removal never fires
                    // (G4 blocking finding 1).
                    _focusNode.requestFocus();
                  }
                : () {};
            instance.onDragStart =
                widget.editable ? (d) => _dragStart(tp, d) : (_) {};
            instance.onDragUpdate =
                widget.editable && _dragKey == tp.key ? _dragUpdate : (_) {};
            instance.onDragEnd =
                widget.editable && _dragKey == tp.key ? _dragEnd : (_) {};
            instance.onDragCancel =
                widget.editable && _dragKey == tp.key ? _gestureCancel : () {};
            instance.shouldClaim =
                (global) => !_overlayControlsContain(tp, global);
            // Long-press unit menu: armed ONLY in non-edit mode and only
            // when the tile has unit alternatives — in edit mode the
            // hold is the drag pick-up and must stay that way.
            instance.holdOpensMenu = !widget.editable && spec.units.isNotEmpty;
            instance.onHold =
                instance.holdOpensMenu ? (_) => _showUnitMenu(tp, spec) : null;
          },
        ),
      },
      child: _TileCard(
        spec: spec,
        scale: widget.scale,
        gridLocalFromGlobal: _globalToGridLocal,
        resizing: _resizeKey == tp.key,
        value: spec.valueFor(widget.snapshot, unitId),
        unit: spec.unitFor(widget.snapshot, unitId),
        good: spec.good?.call(widget.snapshot),
        editable: widget.editable,
        selected: selected,
        onRemove: () => _removeTile(tp.key),
        onResizePanCancel:
            widget.editable && _resizeKey == tp.key ? _gestureCancel : null,
        onResizePanStart: widget.editable ? (d) => _resizeStart(tp, d) : null,
        onResizePanUpdate:
            widget.editable && _resizeKey == tp.key ? _resizeUpdate : null,
        onResizePanEnd:
            widget.editable && _resizeKey == tp.key ? _resizeEnd : null,
      ),
    );
  }

  void _dragStart(TilePlacement tp, DragStartDetails d) {
    _cancelGesture();
    setState(() {
      _dragKey = tp.key;
      _selectedKey = tp.key;
      _focusNode.requestFocus();
      _dragStartLocal = d.localPosition;
      _dragTranslation = Offset.zero;
      _lastPointerGlobal = d.globalPosition;
    });
    _startAutoScroll();
  }

  void _dragUpdate(DragUpdateDetails d) {
    final p = widget.layout.find(_dragKey!);
    if (p == null) return;
    _lastPointerGlobal = d.globalPosition;
    setState(() {
      _dragTranslation = d.localPosition - _dragStartLocal;
      // snap target = the cell under the tile's CENTER (feels like the
      // tile lands under the finger; stable for multi-cell spans), not
      // the top-left corner (on-device feedback)
      final centerX = _x(p.col) + _dragTranslation.dx + _w(p.colSpan) / 2;
      final centerY = _y(p.row) + _dragTranslation.dy + _h(p.rowSpan) / 2;
      _pendingCol = _clampCol(centerX);
      _pendingRow = _clampRow(centerY);
      _pendingValid = widget.layout
          .isFree(_pendingCol, _pendingRow, p.colSpan, p.rowSpan, p.key);
    });
  }

  void _gestureCancel() {
    setState(_cancelGesture);
  }

  /// The tile's long-press unit chooser (non-edit mode; armed by
  /// [TileDragGestureRecognizer.holdOpensMenu]). Shows the catalog's
  /// unit alternatives with the current choice ticked; picking one
  /// reports it to the owner, which persists it per tile key.
  Future<void> _showUnitMenu(TilePlacement tp, TileCatalog spec) async {
    final current = widget.unitIdOf?.call(tp.key);
    final chosen = await showMenuSheet<String>(
      context: context,
      title: '${spec.title} — units',
      items: [
        for (final u in spec.units)
          MenuSheetItem<String>(
            u.id,
            u.label,
            selected: u.id == current,
            trailing: u.symbol,
          ),
      ],
    );
    if (chosen != null && chosen != current) {
      widget.onUnitChanged?.call(tp.key, chosen);
    }
  }

  void _dragEnd(DragEndDetails d) {
    _autoScrollTimer?.cancel();
    _autoScrollTimer = null;
    final key = _dragKey!;
    final p = widget.layout.find(key);
    _dragKey = null;
    _dragTranslation = Offset.zero;
    _pendingValid = false;
    if (p != null && _pendingCol >= 0 && _pendingRow >= 0) {
      if (_pendingCol != p.col || _pendingRow != p.row) {
        final next = _copyLayout();
        if (next.put(key, _pendingCol, _pendingRow, p.colSpan, p.rowSpan)) {
          _commit(next);
          return;
        }
      }
    }
    setState(() {});
  }

  void _resizeStart(TilePlacement tp, DragStartDetails d) {
    _cancelGesture();
    setState(() {
      _resizeKey = tp.key;
      _resizeStartLocal = d.localPosition;
      _resizeStartW = tp.colSpan;
      _resizeStartH = tp.rowSpan;
      _pendingW = tp.colSpan;
      _pendingH = tp.rowSpan;
    });
  }

  void _resizeUpdate(DragUpdateDetails d) {
    final p = widget.layout.find(_resizeKey!);
    if (p == null) return;
    final dx = d.localPosition.dx - _resizeStartLocal.dx;
    final dy = d.localPosition.dy - _resizeStartLocal.dy;
    setState(() {
      _pendingW = (_resizeStartW + ((dx + _g) / (_cw + _g)).floor())
          .clamp(1, widget.layout.columns - p.col);
      _pendingH = (_resizeStartH + ((dy + _g) / (_ch + _g)).floor())
          .clamp(1, TileLayout.maxColumns);
      _pendingValid =
          widget.layout.isFree(p.col, p.row, _pendingW, _pendingH, p.key);
    });
  }

  void _resizeEnd(DragEndDetails d) {
    _autoScrollTimer?.cancel();
    _autoScrollTimer = null;
    final key = _resizeKey!;
    final p = widget.layout.find(key);
    _resizeKey = null;
    _pendingValid = false;
    if (p != null) {
      if (_pendingW != p.colSpan || _pendingH != p.rowSpan) {
        final next = _copyLayout();
        if (next.put(key, p.col, p.row, _pendingW, _pendingH)) {
          _commit(next);
          return;
        }
      }
    }
    setState(() {});
  }
}

final class _Highlight {
  final int col;
  final int row;
  final int colSpan;
  final int rowSpan;
  final bool ok;

  const _Highlight(this.col, this.row, this.colSpan, this.rowSpan, this.ok);
}

/// The stat card itself: label + big value + optional unit + edit chrome.
class _TileCard extends StatelessWidget {
  final TileCatalog spec;
  final double scale;
  final TileDragLocalFromGlobal gridLocalFromGlobal;
  final bool resizing;
  final String? value;
  final String? unit;
  final bool? good;
  final bool editable;
  final bool selected;
  final VoidCallback? onRemove;
  final void Function(DragStartDetails)? onResizePanStart;
  final void Function(DragUpdateDetails)? onResizePanUpdate;
  final void Function(DragEndDetails)? onResizePanEnd;
  final VoidCallback? onResizePanCancel;

  // Value font sized so short values (e.g. "123 m") fill the 1x1 tile's
  // available height; long values shrink to fit via the FittedBox below.
  static const _baseValueFont = 36.0;
  static const _baseMetaFont = 14.0;
  static const _maxScale = 3.0;
  static const _valueUnitGap = 6.0;

  double scaleFloor() => scale;

  const _TileCard({
    required this.spec,
    required this.scale,
    required this.gridLocalFromGlobal,
    required this.resizing,
    required this.value,
    required this.unit,
    required this.good,
    required this.editable,
    required this.selected,
    required this.onRemove,
    required this.onResizePanStart,
    required this.onResizePanUpdate,
    required this.onResizePanEnd,
    required this.onResizePanCancel,
  });

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      // Content scales with the tile's pixel size, capped by the HEIGHT
      // ratio. Java's fontScale = sqrt(area ratio vs the BASE 1x1 cell)
      // grows a wide 2x1 tile's font 1.43x with no extra height to grow
      // into — the FittedBox below then shrinks the value back, even
      // below the 1x1 size (user finding). sqrt(area) is kept for tall
      // tiles, where there IS extra height; a 1x1 tile at layout scale s
      // still renders its text at s (the grid lays out natively scaled).
      final wRatio = constraints.maxWidth / TileGridView.cellW;
      final hRatio = constraints.maxHeight / TileGridView.cellH;
      final areaScale = wRatio > 0 && hRatio > 0 ? sqrt(wRatio * hRatio) : 1.0;
      final scale =
          min(areaScale, hRatio).clamp(scaleFloor(), _maxScale).toDouble();
      // Meta fonts grow at 0.4x the rate when upscaling (Java parity) but
      // must shrink proportionally when downscaling — a fixed-rate meta
      // line overflows small tiles (on-device finding).
      final metaScale = scale < 1.0 ? scale : (scale - 1) * 0.4 + 1;
      final isBad = !(good ?? true);

      return Material(
        color: selected
            ? const Color(0xFF24425F)
            : isBad
                ? const Color(0xFF3A1F1F)
                : const Color(0xFF161B20),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
          side: BorderSide(
            color: selected
                ? const Color(0xFF4A9EFF)
                : isBad
                    ? const Color(0xFF8F3B3B)
                    : const Color(0xFF2A3138),
            width: selected ? 2 : 1,
          ),
        ),
        child: Stack(
          children: [
            Padding(
              // Chrome scales with the content so small tiles don't lose
              // their whole height to fixed padding — the same physics
              // that shrank wide tiles' values.
              padding: EdgeInsets.all(16 * scale),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(spec.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: _baseMetaFont * metaScale,
                        fontWeight: FontWeight.w500,
                        color: Colors.white70,
                      )),
                  const SizedBox(height: 2),
                  // One-line value that shrinks to fit the remaining tile
                  // space instead of wrapping: a wrapping value overflows
                  // a 1x1 tile (on-device finding + G4 note). The unit
                  // sits inline at the value's baseline (no separate unit
                  // line — that wasted a row and left the value small)
                  // and is hidden while there is no value to attach it
                  // to. Bounds are finite (fixed cell size), so Expanded
                  // is safe here.
                  Expanded(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.baseline,
                        textBaseline: TextBaseline.alphabetic,
                        children: [
                          Text(
                            value ?? '—',
                            maxLines: 1,
                            softWrap: false,
                            overflow: TextOverflow.visible,
                            style: TextStyle(
                              fontSize: _baseValueFont * scale,
                              fontWeight: FontWeight.w600,
                              color: Colors.white,
                            ),
                          ),
                          // Hide the unit together with the value:
                          // coordinate tiles render the '—' dash for a
                          // missing fix and must not read "— ° N". The
                          // unit uses the VALUE font size — a smaller
                          // unit inside the shrink-to-fit box renders
                          // inconsistently (user finding); white60 keeps
                          // the visual hierarchy.
                          if (unit != null &&
                              unit!.isNotEmpty &&
                              !TileCatalog.isNoData(value)) ...[
                            SizedBox(width: _valueUnitGap),
                            Text(
                              unit!,
                              maxLines: 1,
                              overflow: TextOverflow.visible,
                              style: TextStyle(
                                fontSize: _baseValueFont * scale,
                                color: Colors.white60,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (editable)
              Positioned(
                top: 0,
                right: 0,
                child: InkWell(
                  onTap: onRemove,
                  child: const Padding(
                    padding: EdgeInsets.all(4),
                    child: Icon(Icons.close, size: 16, color: Colors.white54),
                  ),
                ),
              ),
            if (editable)
              Positioned(
                bottom: 0,
                right: 0,
                child: MouseRegion(
                  cursor: SystemMouseCursors.resizeDownRight,
                  child: RawGestureDetector(
                    behavior: HitTestBehavior.opaque,
                    gestures: <Type, GestureRecognizerFactory>{
                      // Claims the pointer on touch-down: touching the grip
                      // means resize, and the page scroll's vertical
                      // recognizer otherwise beats a pan recognizer for
                      // vertical drags in the gesture arena (on-device
                      // finding — resize was impossible on the phone).
                      TileDragGestureRecognizer:
                          GestureRecognizerFactoryWithHandlers<
                              TileDragGestureRecognizer>(
                        () => TileDragGestureRecognizer(
                          localFromGlobal: gridLocalFromGlobal,
                          claimOnDown: true,
                        ),
                        (instance) {
                          instance.onDragStart =
                              editable ? (onResizePanStart ?? (_) {}) : (_) {};
                          instance.onDragUpdate = editable && resizing
                              ? (onResizePanUpdate ?? (_) {})
                              : (_) {};
                          instance.onDragEnd = editable && resizing
                              ? (onResizePanEnd ?? (_) {})
                              : (_) {};
                          instance.onDragCancel = editable && resizing
                              ? (onResizePanCancel ?? () {})
                              : () {};
                        },
                      ),
                    },
                    child: const SizedBox(
                      width: 28,
                      height: 28,
                      child: Icon(Icons.open_in_full,
                          size: 14, color: Colors.white38),
                    ),
                  ),
                ),
              ),
          ],
        ),
      );
    });
  }
}

/// Dashed placeholder for a free grid cell (Java `grid-cell` style).
class _DashedCell extends StatelessWidget {
  const _DashedCell();

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      painter: _DashedPainter(),
      size: Size.infinite,
    );
  }
}

class _DashedPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = const Color(0xFF3A434B)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    const dash = 6.0;
    final rrect =
        RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(8));

    // dash the rounded-rect path approximately: dash each edge
    final path = Path()..addRRect(rrect);
    for (final metric in path.computeMetrics()) {
      var dist = 0.0;
      while (dist < metric.length) {
        final next = (dist + dash).clamp(0.0, metric.length);
        canvas.drawPath(metric.extractPath(dist, next), paint);
        dist = next + dash;
      }
    }
  }

  @override
  bool shouldRepaint(covariant _DashedPainter oldDelegate) => false;
}
