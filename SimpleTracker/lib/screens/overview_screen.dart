import 'dart:async' show unawaited;
import 'dart:io' show Platform;
import 'dart:math' show min;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/app_state.dart';
import '../models/tracker_colors.dart';
import '../providers/tile_unit_store.dart';
import '../providers/tracker_provider.dart';
import '../ui/tile_catalog.dart';
import '../ui/edit_mode.dart';
import '../ui/menu_sheet.dart';
import '../ui/tile_grid_view.dart';
import '../ui/tile_layout.dart';
import '../ui/tile_layout_store.dart';
import '../widgets/location_qr_widget.dart';

/// Overview screen: connection/devices sidebar (Java `OverviewView`
/// parity) plus the customizable 12-tile grid with persisted layout.
class OverviewScreen extends StatefulWidget {
  const OverviewScreen({super.key});

  @override
  State<OverviewScreen> createState() => _OverviewScreenState();
}

class _OverviewScreenState extends State<OverviewScreen> {
  final TileLayoutStore _store = TileLayoutStore();
  final TileUnitStore _unitStore = TileUnitStore();
  TileLayout _layout = TileLayout.defaultLayout();
  bool _layoutLoaded = false;
  bool _editing = false;

  /// Per-tile unit choice (tile key → unit id), loaded once at startup
  /// and persisted on every change; null entries render the catalog
  /// default until the load lands.
  Map<String, String> _unitIds = {};
  final ScrollController _narrowScroll = ScrollController();
  final GlobalKey _scrollKey = GlobalKey();
  final GlobalKey _gridSectionKey = GlobalKey();
  int _columns = 3;

  @override
  void dispose() {
    _narrowScroll.dispose();
    overviewEditing.value = false;
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _store.loadOrDefault().then((layout) {
      if (!mounted) return;
      setState(() {
        _layout = layout;
        _columns = layout.columns;
        _layoutLoaded = true;
      });
    });
    _unitStore.load().then((units) {
      if (!mounted) return;
      setState(() => _unitIds = units);
    });
  }

  void _unitChanged(String tileKey, String unitId) {
    setState(() {
      _unitIds = {..._unitIds, tileKey: unitId};
    });
    unawaited(_unitStore.save(_unitIds));
  }

  void _layoutChanged(TileLayout next) {
    // The grid's own commit rebuild reads widget.layout this frame, so the
    // new layout must land via setState (G4 blocking finding 2: without it
    // every committed drag/resize/remove visually reverts until the next
    // provider notify).
    setState(() {
      _layout = next;
      _columns = next.columns;
    });
    unawaitedSave(next);
  }

  Future<void> unawaitedSave(TileLayout next) => _store.save(next);

  /// Edit-mode entry (long-press on the grid's blank space): freezes
  /// tab swiping and brings the grid fully into view.
  void _enterEditMode() {
    if (_editing) return;
    setState(() => _editing = true);
    overviewEditing.value = true; // freeze tab swiping
    // the page can still scroll normally in edit mode, but bring the
    // grid fully into view anyway
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = _gridSectionKey.currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(ctx,
            duration: const Duration(milliseconds: 300));
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final provider = Provider.of<TrackerProvider>(context);
    final snapshot = TileSnapshot(
      connected: provider.isConnected,
      telemetry: provider.telemetry,
      remoteFix: provider.telemetry?.remoteFix,
      lastPacketAge: provider.lastPacketAge,
      remoteOnline: provider.isRemoteOnline,
      state: provider.state,
      groundStationUid: provider.groundStationUid,
      selectedRemoteUid: provider.selectedRemoteUID,
      selectedRemoteLabel: provider.displayNameFor(provider.selectedRemoteUID),
    );

    final sidebar = _buildSidebar(context, provider);

    // The grid + QR at their natural sizes (used directly in the narrow
    // layout and inside the scrollable area on desktop). Edit mode is
    // entered by long-pressing the grid's blank space (the grid's own
    // background layer decides what counts as blank — tile touches are
    // never intercepted), consistent with the other long-press menus;
    // while editing the toolbar replaces the blank-canvas gesture.
    final gridSection = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_editing) _buildEditToolbar(provider),
        _buildScaledGrid(snapshot),
        // QR lives on the map screen in the Java reference; keep the
        // overview QR too (Flutter-native extra) fed by the remote fix.
        Padding(
          padding: const EdgeInsets.all(8),
          child: LocationQrWidget(
            latitude: provider.telemetry?.remoteFix?.latitude,
            longitude: provider.telemetry?.remoteFix?.longitude,
          ),
        ),
      ],
    );

    return LayoutBuilder(builder: (context, constraints) {
      if (constraints.maxWidth < 900) {
        // narrow (e.g. Android portrait): stack vertically, everything at
        // natural height inside ONE scroll view. No Expanded here — an
        // Expanded under an unbounded-height Column is a flex error that
        // breaks the whole center section on phones (on-device finding).
        //
        // Scrolling stays ENABLED in edit mode: touches on empty space
        // scroll the page, touches on tiles start tile drags (the tile's
        // recognizer wins the gesture arena now that the grid lays out
        // natively at scale). Off-screen tiles are reached by dragging a
        // tile to a screen edge — TileGridView auto-scrolls the page
        // under the finger while a drag is in progress.
        return SingleChildScrollView(
          key: _scrollKey,
          controller: _narrowScroll,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              sidebar,
              KeyedSubtree(key: _gridSectionKey, child: gridSection),
            ],
          ),
        );
      }
      // desktop: sidebar fixed, center bounded so the grid area scrolls
      // within the remaining height.
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 430, child: sidebar),
          const VerticalDivider(),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: SingleChildScrollView(child: gridSection),
                ),
              ],
            ),
          ),
        ],
      );
    });
  }

  /// Scales the grid down to the available width with Transform.scale —
  /// hit-test-aware, unlike FittedBox (whose proxy hit-testing ignores the
  /// child's scale and broke tile taps/drags on scaled-down grids).
  Widget _buildScaledGrid(TileSnapshot snapshot) {
    if (!_layoutLoaded) return const SizedBox.shrink();
    return LayoutBuilder(builder: (context, constraints) {
      final natural =
          TileGridView.naturalSize(layout: _layout, editable: _editing);
      final scale = constraints.maxWidth.isFinite
          ? min(1.0, constraints.maxWidth / natural.width)
          : 1.0;
      // native layout scale — the widget itself lays out at the scaled
      // size (hit tests + drag deltas exact). No paint-time wrappers.
      return TileGridView(
        layout: _layout,
        editable: _editing,
        snapshot: snapshot,
        scale: scale,
        autoScrollController: _narrowScroll,
        autoScrollBoundsKey: _scrollKey,
        onLayoutChanged: _layoutChanged,
        unitIdOf: (tileKey) => _unitIds[tileKey],
        onUnitChanged: _unitChanged,
        onBackgroundLongPress: _enterEditMode,
      );
    });
  }

  // ------------------------------------------------------------- header

  /// The edit-mode toolbar (only shown while editing): Add Tile, columns
  /// stepper, Reset, hint text, Done.
  Widget _buildEditToolbar(TrackerProvider provider) {
    final unplaced =
        TileCatalog.all.where((t) => _layout.find(t.key) == null).toList();
    return Padding(
      padding: const EdgeInsets.all(8),
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        runSpacing: 8,
        children: [
          PopupMenuButton<String>(
            tooltip: 'Add Tile',
            onSelected: (key) {
              final spot = _layout.firstFree(1, 1) ?? [0, _layout.rows()];
              final next = TileLayout(_layout.columns, _layout.placements);
              next.put(key, spot[0], spot[1], 1, 1);
              setState(() => _layout = next);
              _store.save(next);
            },
            itemBuilder: (context) => [
              for (final t in unplaced)
                PopupMenuItem(value: t.key, child: Text(t.title)),
              if (unplaced.isEmpty)
                const PopupMenuItem(
                    enabled: false, child: Text('All tiles placed')),
            ],
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              decoration: BoxDecoration(
                border: Border.all(color: Colors.white38),
                borderRadius: BorderRadius.circular(20),
              ),
              child: const Text('Add Tile'),
            ),
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('Columns'),
              IconButton(
                onPressed:
                    _columns > 1 ? () => _setColumns(_columns - 1) : null,
                icon: const Icon(Icons.remove),
              ),
              Text('$_columns'),
              IconButton(
                onPressed: _columns < TileLayout.maxColumns
                    ? () => _setColumns(_columns + 1)
                    : null,
                icon: const Icon(Icons.add),
              ),
            ],
          ),
          OutlinedButton(
            onPressed: () {
              final next = TileLayout.defaultLayout();
              setState(() {
                _layout = next;
                _columns = next.columns;
              });
              _store.save(next);
            },
            child: const Text('Reset'),
          ),
          const Text(
            'Drag to move · drag the corner grip to resize · '
            'click × (or select and press X/Delete) to remove',
            style: TextStyle(fontSize: 12, color: Colors.white54),
          ),
          FilledButton(
            onPressed: () {
              setState(() => _editing = false);
              overviewEditing.value = false; // re-enable scroll + tab swipe
            },
            child: const Text('Done'),
          ),
        ],
      ),
    );
  }

  void _setColumns(int value) {
    final next = TileLayout(_layout.columns, _layout.placements);
    next.setColumns(value);
    setState(() {
      _layout = next;
      _columns = value;
    });
    _store.save(next);
  }

  // ------------------------------------------------------------- sidebar

  Widget _buildSidebar(BuildContext context, TrackerProvider provider) {
    return SingleChildScrollView(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Desktop keeps the manual connection section (Java parity).
            // On Android the provider's port scanner auto-connects to the
            // single attached tracker, so the dropdown/refresh/connect
            // controls are noise there — hide the whole section.
            if (!Platform.isAndroid) ...[
              const Text('Connection',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
              const SizedBox(height: 8),
              Row(children: [
                Expanded(
                  child: DropdownButtonFormField<String>(
                    initialValue: provider.selectedPort,
                    hint: const Text('Select Port'),
                    items: provider.availablePorts
                        .map((p) => DropdownMenuItem(value: p, child: Text(p)))
                        .toList(),
                    onChanged: provider.isConnected
                        ? null
                        : (value) => provider.selectPort(value),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton(
                  tooltip: 'Refresh ports',
                  onPressed: () => provider.selectPort(provider.selectedPort),
                  icon: const Icon(Icons.refresh),
                ),
              ]),
              const SizedBox(height: 8),
              ElevatedButton(
                onPressed: provider.state == TrackerState.connecting
                    ? null
                    : (provider.isConnected
                        ? provider.disconnect
                        : provider.connect),
                child: Text(provider.isConnected ? 'Disconnect' : 'Connect'),
              ),
              const Divider(height: 32),
            ],
            const Text('Devices',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
            const SizedBox(height: 8),
            if (provider.isScanning)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Discovery · scanning…'),
                    SizedBox(height: 4),
                    LinearProgressIndicator(),
                  ],
                ),
              ),
            Row(children: [
              Expanded(
                child: OutlinedButton(
                  // CR-4 model: scan when connected and not listening. The
                  // scan cycle interleaves DISCOVER windows and (cap 4)
                  // channel-audit sweeps, so "scanning" covers both.
                  onPressed: provider.isConnected && !provider.isListening
                      ? (provider.isScanning
                          ? provider.stopScan
                          : provider.startScan)
                      : null,
                  child: Text(provider.isScanning ? 'Stop Scan' : 'Start Scan'),
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton(
                onPressed: provider.discoveredDevices.isNotEmpty
                    ? provider.clearDiscoveredDevices
                    : null,
                child: const Text('Clear Devices'),
              ),
            ]),
            const SizedBox(height: 8),
            if (provider.discoveredDevices.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 16),
                child: Text('No devices found yet. Press "Start Scan"',
                    style: TextStyle(color: Colors.white54)),
              )
            else
              ...provider.discoveredDevices.entries.map((entry) {
                final device = entry.value;
                final isListened = provider.selectedRemoteUID == device.uid;
                return _DeviceRow(
                  displayName:
                      provider.displayNameFor(device.uid) ?? device.uid,
                  // The chip is always present: an unassigned tracker
                  // shows the default (palette Red), matching its pin.
                  chipColor: provider.trackerColorFor(device.uid) ??
                      TrackerColors.defaultColor,
                  rssi: device.rssi,
                  channelLabel: device.channelLabel,
                  listened: isListened,
                  connecting: isListened &&
                      provider.isListening == false &&
                      provider.selectedRemoteUID == device.uid &&
                      provider.state == TrackerState.connecting,
                  // CR-4: one action per row - Listen (tune + subscribe;
                  // the pair handshake is invisible when the channel is
                  // unknown) / Stop (unsubscribe + radio restore).
                  canListen: provider.isConnected,
                  onStop: () => provider.selectRemoteUID(null),
                  onListen: () => provider.selectRemoteUID(device.uid),
                  onLongPress: (details) =>
                      _showTrackerMenu(context, device.uid),
                );
              }),
          ],
        ),
      ),
    );
  }

  /// Long-press entry point for per-tracker actions. Rename and Set
  /// colour are the entries; further actions go in [_TrackerAction] and
  /// the items below.
  Future<void> _showTrackerMenu(BuildContext context, String uid) async {
    final provider = Provider.of<TrackerProvider>(context, listen: false);
    final action = await showMenuSheet<_TrackerAction>(
      context: context,
      title: '${provider.displayNameFor(uid) ?? uid} — actions',
      items: const [
        MenuSheetItem<_TrackerAction>(
          _TrackerAction.rename,
          'Rename',
          icon: Icons.edit_outlined,
        ),
        MenuSheetItem<_TrackerAction>(
          _TrackerAction.setColour,
          'Set colour',
          icon: Icons.palette_outlined,
        ),
      ],
    );
    if (action == null || !mounted) return;
    if (action == _TrackerAction.rename) {
      await _promptRename(uid);
    } else if (action == _TrackerAction.setColour) {
      await _promptColour(uid);
    }
  }

  /// The colour picker: the fixed [TrackerColors] palette with the
  /// current choice ticked, plus a None row that clears the colour
  /// (mirroring how an empty name clears the label).
  Future<void> _promptColour(String uid) async {
    final provider = Provider.of<TrackerProvider>(context, listen: false);
    final current = provider.trackerColorIdFor(uid);
    final chosen = await showMenuSheet<String?>(
      context: context,
      title: '${provider.displayNameFor(uid) ?? uid} — colour',
      items: [
        // '' is the None sentinel (a null pop means the sheet was
        // dismissed without a choice).
        MenuSheetItem<String?>('', 'None', selected: current == null),
        for (final option in TrackerColors.all)
          MenuSheetItem<String?>(
            option.id,
            option.label,
            swatch: option.color,
            selected: option.id == current,
          ),
      ],
    );
    if (chosen == null) return;
    await provider.setTrackerColor(uid, chosen.isEmpty ? null : chosen);
  }

  Future<void> _promptRename(String uid) async {
    final provider = Provider.of<TrackerProvider>(context, listen: false);
    final controller =
        TextEditingController(text: provider.trackerNameFor(uid) ?? '');
    try {
      final name = await showDialog<String>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Rename tracker'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('UID $uid',
                  style: const TextStyle(fontSize: 12, color: Colors.white54)),
              const SizedBox(height: 12),
              TextField(
                controller: controller,
                autofocus: true,
                maxLength: 40,
                decoration: const InputDecoration(
                  labelText: 'Name',
                  hintText: 'Leave empty to use the UID',
                  border: OutlineInputBorder(),
                ),
                onSubmitted: (value) => Navigator.of(dialogContext).pop(value),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(controller.text),
              child: const Text('Save'),
            ),
          ],
        ),
      );
      if (name == null) return;
      await provider.setTrackerName(uid, name);
    } finally {
      controller.dispose();
    }
  }
}

/// Actions offered by the tracker row's long-press menu. Append new ones
/// here and to the menu items in [_OverviewScreenState._showTrackerMenu].
enum _TrackerAction { rename, setColour }

final class _DeviceRow extends StatelessWidget {
  /// Assigned name when one exists, otherwise the uid.
  final String displayName;
  final int rssi;
  final String channelLabel;

  /// The tracker's assigned colour (always non-null at the call site —
  /// the chip renders the default when nothing is assigned).
  final Color? chipColor;

  /// This row is the tracker the app is (or is about to be) listening to.
  final bool listened;

  /// The listen flow's transient (channel audit / invisible pair) — the
  /// button shows a disabled "Connecting…" until telemetry flows.
  final bool connecting;
  final bool canListen;
  final VoidCallback onStop;
  final VoidCallback onListen;
  final void Function(LongPressStartDetails details) onLongPress;

  const _DeviceRow({
    required this.displayName,
    required this.rssi,
    required this.channelLabel,
    required this.chipColor,
    required this.listened,
    required this.connecting,
    required this.canListen,
    required this.onStop,
    required this.onListen,
    required this.onLongPress,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onLongPressStart: onLongPress,
      child: Card(
        color: listened ? const Color(0xFF1E2B38) : const Color(0xFF161B20),
        margin: const EdgeInsets.symmetric(vertical: 4),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(children: [
            // The tracker's colour chip: a rounded square left of the
            // row content, always present (the default colour until a
            // colour is assigned).
            if (chipColor != null) ...[
              Container(
                width: 14,
                height: 14,
                decoration: BoxDecoration(
                  color: chipColor,
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
              const SizedBox(width: 10),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(displayName,
                      style: const TextStyle(fontWeight: FontWeight.bold)),
                  Text(
                      listened
                          ? 'listening · $channelLabel · RSSI $rssi dBm'
                          : '$channelLabel · RSSI $rssi dBm',
                      style:
                          const TextStyle(fontSize: 12, color: Colors.white54)),
                ],
              ),
            ),
            ElevatedButton(
              // CR-4: one action per row. While connecting (the invisible
              // pair / audit sweep) the button is disabled and says so.
              onPressed: connecting ? null : (listened ? onStop : onListen),
              style: ElevatedButton.styleFrom(
                backgroundColor: listened ? const Color(0xFF2F7D3F) : null,
              ),
              child: Text(
                  listened ? 'Stop' : (connecting ? 'Connecting…' : 'Listen')),
            ),
          ]),
        ),
      ),
    );
  }
}
