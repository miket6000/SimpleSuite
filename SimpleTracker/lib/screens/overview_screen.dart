import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/app_state.dart';
import '../providers/tracker_provider.dart';
import '../ui/tile_catalog.dart';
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
  int _columns = 3;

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
    );

    final sidebar = _buildSidebar(context, provider);

    // The grid + QR at their natural sizes (used directly in the narrow
    // layout and inside the scrollable area on desktop).
    final gridSection = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildHeader(provider),
        _layoutLoaded
            ? FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.topLeft,
                child: TileGridView(
                  layout: _layout,
                  editable: _editing,
                  snapshot: snapshot,
                  onLayoutChanged: _layoutChanged,
                ),
              )
            : const SizedBox.shrink(),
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
        return SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [sidebar, gridSection],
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

  // ------------------------------------------------------------- header

  Widget _buildHeader(TrackerProvider provider) {
    if (!_editing) {
      return Padding(
        padding: const EdgeInsets.all(8),
        child: Align(
          alignment: Alignment.centerRight,
          child: OutlinedButton(
            onPressed: () => setState(() => _editing = true),
            child: const Text('Customise'),
          ),
        ),
      );
    }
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
            onPressed: () => setState(() => _editing = false),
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
                  paired: device.isPaired,
                  rssi: device.rssi,
                  channelName: device.channelName,
                  tracked: isTracked,
                  // Java enables Track on every row whenever connected, so
                  // a user can re-subscribe to a different device
                  // mid-session (G4 blocking finding 4).
                  canTrack: provider.isConnected,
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
  final String? channelName;
  final bool tracked;
  final bool canTrack;
  final VoidCallback onTrack;

  const _DeviceRow({
    required this.uid,
    required this.paired,
    required this.rssi,
    required this.channelName,
    required this.tracked,
    required this.canTrack,
    required this.onTrack,
  });

  @override
  Widget build(BuildContext context) {
    final meta = channelName ?? 'CH—';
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
            child: Text(tracked ? 'Tracking' : 'Track'),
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
