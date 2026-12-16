import 'dart:io' show Platform;
import 'dart:math' show min;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/app_state.dart';
import '../providers/tracker_provider.dart';
import '../ui/tile_catalog.dart';
import '../ui/edit_mode.dart';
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
  TileLayout _layout = TileLayout.defaultLayout();
  bool _layoutLoaded = false;
  bool _editing = false;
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
    );

    final sidebar = _buildSidebar(context, provider);

    // The grid + QR at their natural sizes (used directly in the narrow
    // layout and inside the scrollable area on desktop). In edit mode the
    // toolbar replaces the Customise entry button (which lives BELOW the
    // grid — field ergonomics).
    final gridSection = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_editing) _buildEditToolbar(provider),
        _buildScaledGrid(snapshot),
        if (!_editing)
          Padding(
            padding: const EdgeInsets.all(8),
            child: Align(
              alignment: Alignment.centerRight,
              child: OutlinedButton(
                onPressed: () {
                  setState(() => _editing = true);
                  overviewEditing.value = true; // freeze tab swiping
                  // the page can still scroll normally in edit mode, but
                  // bring the grid fully into view anyway
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    final ctx = _gridSectionKey.currentContext;
                    if (ctx != null) {
                      Scrollable.ensureVisible(ctx,
                          duration: const Duration(milliseconds: 300));
                    }
                  });
                },
                child: const Text('Customise'),
              ),
            ),
          ),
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
      final natural = TileGridView.naturalSize(
          layout: _layout, editable: _editing);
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
      );
    });
  }

  // ------------------------------------------------------------- header

  /// The edit-mode toolbar (only shown while editing): Add Tile, columns
  /// stepper, Reset, hint text, Done.
  Widget _buildEditToolbar(TrackerProvider provider) {
    final unplaced = TileCatalog.all
        .where((t) => _layout.find(t.key) == null)
        .toList();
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
              padding: const EdgeInsets.symmetric(
                  horizontal: 16, vertical: 10),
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
                onPressed: _columns > 1
                    ? () => _setColumns(_columns - 1)
                    : null,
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
                child: Text(
                    provider.isConnected ? 'Disconnect' : 'Connect'),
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
                  // Java disables Start Scan while PAIRING/TRACKING
                  onPressed: provider.isConnected &&
                          provider.state != TrackerState.pairing &&
                          provider.state != TrackerState.tracking
                      ? (provider.isScanning
                          ? provider.stopScan
                          : provider.startScan)
                      : null,
                  child: Text(provider.isScanning
                      ? 'Stop Scan'
                      : 'Start Scan'),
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
                child: Text(
                    'No devices found yet. Press "Start Scan"',
                    style: TextStyle(color: Colors.white54)),
              )
            else
              ...provider.discoveredDevices.entries.map((entry) {
                final device = entry.value;
                final isTracked = provider.selectedRemoteUID == device.uid;
                return _DeviceRow(
                  uid: device.uid,
                  paired: device.isPaired || device.pairedElsewhere,
                  rssi: device.rssi,
                  channelLabel: device.channelLabel,
                  tracked: isTracked,
                  // Java enables Track on every row whenever connected, so
                  // a user can re-subscribe to a different device
                  // mid-session (G4 blocking finding 4). CR-2: a device
                  // paired ELSEWHERE gets a Listen affordance (passive
                  // v2.1 listen-only subscription, provider.listenOnlyUid)
                  // instead of a pair attempt that could only time out.
                  canTrack: provider.isConnected,
                  foreign: device.pairedElsewhere,
                  listenOnly: provider.isListenOnly,
                  onTrack: () => provider.selectRemoteUID(device.uid),
                );
              }),
          ],
        ),
      ),
    );
  }
}

final class _DeviceRow extends StatelessWidget {
  final String uid;
  final bool paired;
  final int rssi;
  final String channelLabel;
  final bool tracked;
  final bool canTrack;
  final bool foreign;
  final bool listenOnly;
  final VoidCallback onTrack;

  const _DeviceRow({
    required this.uid,
    required this.paired,
    required this.rssi,
    required this.channelLabel,
    required this.tracked,
    required this.canTrack,
    required this.foreign,
    required this.listenOnly,
    required this.onTrack,
  });

  @override
  Widget build(BuildContext context) {
    final meta = channelLabel;
    return Card(
      color: tracked ? const Color(0xFF1E2B38) : const Color(0xFF161B20),
      margin: const EdgeInsets.symmetric(vertical: 4),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  Text(uid, style: const TextStyle(fontWeight: FontWeight.bold)),
                  const SizedBox(width: 8),
                  _Badge(
                      label: paired ? 'PAIRED' : 'NEW',
                      color: paired
                          ? const Color(0xFF2F7D3F)
                          : const Color(0xFF4A9EFF)),
                ]),
                Text('$meta · RSSI $rssi dBm',
                    style:
                        const TextStyle(fontSize: 12, color: Colors.white54)),
              ],
            ),
          ),
          ElevatedButton(
            onPressed: canTrack ? onTrack : null,
            style: ElevatedButton.styleFrom(
              backgroundColor:
                  tracked ? const Color(0xFF2F7D3F) : null,
            ),
            // CR-2 listen-only: a paired-elsewhere device is tracked
            // passively — the wording says so; 'PAIRED' badge + channel
            // stay honest about whose pair it is.
            child: Text(tracked
                ? (listenOnly ? 'Listening' : 'Tracking')
                : (foreign ? 'Listen' : 'Track')),
          ),
        ]),
      ),
    );
  }
}

final class _Badge extends StatelessWidget {
  final String label;
  final Color color;

  const _Badge({required this.label, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.2),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color),
      ),
      child: Text(label,
          style: TextStyle(
              fontSize: 10, color: color, fontWeight: FontWeight.bold)),
    );
  }
}
