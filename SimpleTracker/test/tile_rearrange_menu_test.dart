import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gps_tracker/models/app_state.dart';
import 'package:gps_tracker/ui/tile_catalog.dart';
import 'package:gps_tracker/ui/tile_grid_view.dart';
import 'package:gps_tracker/ui/tile_layout.dart';

/// Widget tests for the tile long-press menu's edit-mode entry: EVERY
/// tile opens a menu in non-edit mode — the unit alternatives where the
/// tile has them, always with "Rearrange Tiles" as the bottom row (the
/// edit-mode entry, replacing the old Customise button and the
/// too-small blank-canvas long-press).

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
  required String tileKey,
  required bool editable,
  String? unitId,
  required void Function(String tileKey, String unitId) onUnitChanged,
  required void Function() onEditRequested,
}) async {
  // One 1x1 tile at (0,0) on a 3-column grid: cellW 210, cellH 110,
  // pad 16 → centred in the 800x600 test surface at (57, 229); the tile
  // occupies (73, 245)-(283, 355) global, centre (178, 300).
  final layout = TileLayout(3, [TilePlacement(tileKey, 0, 0, 1, 1)]);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Center(
          child: TileGridView(
            layout: layout,
            editable: editable,
            snapshot: emptySnapshot,
            unitIdOf: (_) => unitId,
            onUnitChanged: onUnitChanged,
            onEditRequested: onEditRequested,
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

/// Opens the tile menu with a long-press on the single tile's centre.
Future<void> openMenu(WidgetTester tester) async {
  await tester.longPressAt(const Offset(178, 300));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

Future<void> pickRow(WidgetTester tester, String label) async {
  await tester.tap(find.text(label));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump(const Duration(milliseconds: 300));
}

void main() {
  testWidgets('a tile with units lists them first, Rearrange Tiles last',
      (tester) async {
    var edits = 0;
    await pumpGrid(
      tester,
      tileKey: 'altitude',
      editable: false,
      onUnitChanged: (_, __) {},
      onEditRequested: () => edits++,
    );

    await openMenu(tester);
    expect(find.text('Rearrange Tiles'), findsOneWidget);
    expect(find.text('Metres'), findsOneWidget);
    expect(find.text('Feet'), findsOneWidget);

    // The bottom row of the sheet is the Rearrange action.
    final rows = tester.widgetList<ListTile>(find.byType(ListTile)).toList();
    expect((rows.last.title! as Text).data, 'Rearrange Tiles');

    await pickRow(tester, 'Rearrange Tiles');
    expect(edits, 1);
  });

  testWidgets('a tile without units still gets the Rearrange Tiles menu',
      (tester) async {
    var edits = 0;
    await pumpGrid(
      tester,
      tileKey: 'rssi',
      editable: false,
      onUnitChanged: (_, __) {},
      onEditRequested: () => edits++,
    );

    await openMenu(tester);
    expect(find.text('Rearrange Tiles'), findsOneWidget);
    expect(find.text('Metres'), findsNothing); // no unit rows

    await pickRow(tester, 'Rearrange Tiles');
    expect(edits, 1);
  });

  testWidgets('picking a unit still reports it and never enters edit',
      (tester) async {
    var edits = 0;
    String? picked;
    await pumpGrid(
      tester,
      tileKey: 'altitude',
      editable: false,
      onUnitChanged: (__, unitId) => picked = unitId,
      onEditRequested: () => edits++,
    );

    await openMenu(tester);
    await pickRow(tester, 'Feet');
    expect(picked, 'ft');
    expect(edits, 0);
  });

  testWidgets('no menu while editing (the hold is the drag pick-up)',
      (tester) async {
    await pumpGrid(
      tester,
      tileKey: 'altitude',
      editable: true,
      onUnitChanged: (_, __) {},
      onEditRequested: () {},
    );

    await tester.longPressAt(const Offset(178, 300));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Rearrange Tiles'), findsNothing);
  });
}
