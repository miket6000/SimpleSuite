import 'dart:async';

import 'package:flutter/gestures.dart';

/// Recognizer for grid tiles: on a MOUSE the drag claims the pointer
/// immediately (Java desktop parity — click and drag); on TOUCH the drag
/// claims the pointer after a short hold (~220 ms, the Android
/// home-screen pattern). Holding still picks the tile up; moving before
/// the hold elapses rejects the recognizer so the enclosing scroll view
/// wins and the page scrolls instead (tiles must not steal scroll
/// gestures — on-device finding: a plain pan recognizer loses vertical
/// drags to the page scroll's vertical recognizer).
///
/// A pointer released without significant movement (and without the drag
/// having started) counts as a tap ([onTap]) — used for tile selection.
///
/// MENU MODE ([holdOpensMenu], non-edit mode only): the hold instead
/// opens the tile's long-press menu ([onHold], e.g. the unit chooser) at
/// the standard ~450 ms long-press cadence — deliberately longer than the
/// 220 ms edit-mode pick-up so the two holds never feel like the same
/// gesture. The pointer is still claimed when the hold elapses, so the
/// page scroll cannot win and the rest of the gesture is swallowed by
/// the (non-edit) no-op drag callbacks. Movement before the hold still
/// rejects, so flick-scrolling a page of tiles is unchanged; in edit
/// mode the menu is never armed and the hold remains the drag pick-up.
typedef TileDragLocalFromGlobal = Offset Function(Offset global);

class TileDragGestureRecognizer extends OneSequenceGestureRecognizer {
  TileDragGestureRecognizer({
    required this.localFromGlobal,
    this.holdDelay = const Duration(milliseconds: 220),
    this.claimOnDown = false,
    this.slop = 18.0,
    super.supportedDevices,
    super.debugOwner,
  });

  // Assigned by the RawGestureDetector initializer on every build (the
  // recognizer instance is reused across builds, so constructor-captured
  // closures go stale with the first build's state).
  void Function(DragStartDetails details) onDragStart = (_) {};
  void Function(DragUpdateDetails details) onDragUpdate = (_) {};
  void Function(DragEndDetails details) onDragEnd = (_) {};
  void Function() onDragCancel = () {};
  void Function() onTap = () {};

  /// Converts global positions to the grid's local coordinates.
  TileDragLocalFromGlobal localFromGlobal;

  /// Fired when the hold elapses AND [holdOpensMenu] is set (non-edit
  /// mode on a tile with a long-press menu): opens the menu while the
  /// pointer is still down. Assigned by the detector initializer like
  /// the callbacks — constructor args go stale across rebuilds (the
  /// recognizer instance is reused).
  void Function(Offset globalPosition)? onHold;

  /// Menu mode: the hold opens the long-press menu instead of claiming
  /// the drag, at the [holdMenuDelay] cadence. Never set in edit mode,
  /// where the hold must remain the drag pick-up.
  bool holdOpensMenu = false;

  /// Long-press cadence for menu mode (standard Android long-press,
  /// deliberately longer than the 220 ms edit-mode pick-up).
  static const Duration holdMenuDelay = Duration(milliseconds: 450);

  /// Called per pointer-down: false rejects the claim immediately so
  /// overlay controls (the resize grip, the remove button) keep working.
  bool Function(Offset globalPosition) shouldClaim = (_) => true;

  /// How long a touch must hold still before the drag claims the pointer.
  final Duration holdDelay;

  /// Claims the pointer IMMEDIATELY on touch-down (no hold, no scroll
  /// competition). Used for dedicated controls like the resize grip —
  /// touching a grip means resize, so it must always win the arena (the
  /// page scroll's vertical recognizer otherwise beats a pan recognizer
  /// for vertical drags — on-device finding).
  final bool claimOnDown;

  final double slop;

  int? _pointer;
  Offset _downGlobal = Offset.zero;
  bool _accepted = false;
  bool _moved = false;
  Timer? _holdTimer;

  @override
  void addAllowedPointer(PointerDownEvent event) {
    if (!shouldClaim(event.position)) {
      // overlay control (grip / remove button): stay out of the arena
      // entirely so its own recognizers resolve normally
      return;
    }
    super.addAllowedPointer(event);
    _pointer = event.pointer;
    _downGlobal = event.position;
    _accepted = false;
    _moved = false;
    if (claimOnDown ||
        (event.kind == PointerDeviceKind.mouse && !holdOpensMenu)) {
      _claim();
    } else {
      _holdTimer = Timer(holdOpensMenu ? holdMenuDelay : holdDelay, _claim);
    }
  }

  void _claim() {
    _holdTimer?.cancel();
    _holdTimer = null;
    if (_accepted || _pointer == null) return;
    _accepted = true;
    resolve(GestureDisposition.accepted);
    // Menu mode: the hold means "open the tile's menu", not "pick the
    // tile up". Claiming closes the arena (the page scroll must not win)
    // and the remaining drag callbacks are no-ops in non-edit mode —
    // onDragStart is deliberately not fired: a menu open is not a drag.
    if (holdOpensMenu) {
      onHold?.call(_downGlobal);
    } else {
      onDragStart(DragStartDetails(
        globalPosition: _downGlobal,
        localPosition: localFromGlobal(_downGlobal),
      ));
    }
  }

  void _reject() {
    _holdTimer?.cancel();
    _holdTimer = null;
    if (_pointer != null) {
      resolve(GestureDisposition.rejected);
      stopTrackingPointer(_pointer!);
      _pointer = null;
    }
  }

  @override
  void handleEvent(PointerEvent event) {
    if (_pointer != event.pointer) return;
    if (event is PointerMoveEvent) {
      final moved = (event.position - _downGlobal).distance;
      if (!_accepted) {
        if (moved > slop) {
          // moved before the hold elapsed: this is a scroll/fling —
          // reject so the enclosing scroll view owns the gesture
          _reject();
        }
        return;
      }
      if (!_moved && moved > slop) _moved = true;
      onDragUpdate(DragUpdateDetails(
        globalPosition: event.position,
        localPosition: localFromGlobal(event.position),
        delta: event.delta,
      ));
    } else if (event is PointerUpEvent) {
      if (_accepted) {
        if (!_moved) onTap();
        onDragEnd(DragEndDetails(
          velocity: const Velocity(pixelsPerSecond: Offset.zero),
        ));
      } else {
        // quick tap on a touch device
        onTap();
      }
      _reset();
    } else if (event is PointerCancelEvent) {
      if (_accepted) onDragCancel();
      _reset();
    }
  }

  void _reset() {
    _holdTimer?.cancel();
    _holdTimer = null;
    _pointer = null;
    _accepted = false;
    _moved = false;
  }

  @override
  void acceptGesture(int pointer) {}

  @override
  void rejectGesture(int pointer) {
    if (pointer == _pointer) _reject();
  }

  @override
  void didStopTrackingLastPointer(int pointer) {
    // arena closed without a terminal event; clean up
    _reset();
  }

  @override
  void dispose() {
    _holdTimer?.cancel();
    super.dispose();
  }

  @override
  String get debugDescription => 'tileDrag';
}
