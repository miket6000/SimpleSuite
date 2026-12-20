import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gps_tracker/models/app_state.dart';
import 'package:gps_tracker/ui/tile_catalog.dart';
import 'package:gps_tracker/ui/tile_grid_view.dart';
import 'package:gps_tracker/ui/tile_layout.dart';

/// Widget tests for the grid's blank-canvas long-press (edit-mode entry,
/// replacing the old Customise button): long-pressing genuinely empty
/// grid space fires the callback, touches on tiles never do (the opaque
/// tile cards are hit-tested above the background layer), and the
/// gesture is not armed while already editing.

TileSnapshot get emptySnapshot => TileSnapshot(
      connected: false,
      telemetry: null,
      remoteFix: null,
      lastPacketAge: null,
      remoteOnline: false,
      state: TrackerState.idle,
      groundStationUid: null,
      selectedRemoteUid: null,
    );

Future<void> pumpGrid(
  WidgetTester tester, {
  required bool editable,
  required ValueChanged<int> onBlankLongPress,
}) async {
  // One 1x1 RSSI tile at (0,0) on a 3-column grid: cellW 210, cellH 110,
  // pad 16, gap 12 → grid 686x142, centred in the 800x600 test surface
  // at (57, 229). The tile occupies (73, 245)-(283, 355) global.
  final layout = TileLayout(3, const [TilePlacement('rssi', 0, 0, 1, 1)]);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Center(
          child: TileGridView(
            layout: layout,
            editable: editable,
            snapshot: emptySnapshot,
            onBackgroundLongPress: () => onBlankLongPress(0),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  testWidgets('long-press on blank grid space fires the callback',
      (tester) async {
    var presses = 0;
    await pumpGrid(tester, editable: false, onBlankLongPress: (_) => presses++);

    // A free cell right of the single tile: blank grid canvas.
    await tester.longPressAt(const Offset(457, 289));
    expect(presses, 1);
  });

  testWidgets('long-press on the grid padding is also blank space',
      (tester) async {
    var presses = 0;
    await pumpGrid(tester, editable: false, onBlankLongPress: (_) => presses++);

    // The top-left inner padding corner, outside every tile.
    await tester.longPressAt(const Offset(63, 235));
    expect(presses, 1);
  });

  testWidgets('long-press on a tile never reaches the blank layer',
      (tester) async {
    var presses = 0;
    await pumpGrid(tester, editable: false, onBlankLongPress: (_) => presses++);

    // The tile claims its own pointer (hold-to-claim within 220 ms) and
    // is hit-tested above the background, so the blank-canvas gesture
    // must not fire.
    await tester.longPressAt(const Offset(178, 300));
    expect(presses, 0);
  });

  testWidgets('blank long-press is not armed while editing', (tester) async {
    var presses = 0;
    await pumpGrid(tester, editable: true, onBlankLongPress: (_) => presses++);

    await tester.longPressAt(const Offset(457, 289));
    expect(presses, 0);
  });
}
