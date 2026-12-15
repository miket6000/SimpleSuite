import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'status_indicator.dart';

import '../models/app_state.dart';
import '../providers/tracker_provider.dart';

/// Bottom status bar. Java `StatusBar` parity: state dot + display name +
/// GS Port, GS UID, Remote, RSSI, Packet Age fields; the four
/// status-indicator dots (Tracker GPS Fix / Tracker Online / Local GPS Fix /
/// GS Connected) are a kept Flutter-native extra below.
class StatusBar extends StatelessWidget {
  final bool isGpsFix;
  final bool isTrackerOnline;
  final bool isLocalGPSFix;
  final bool isConnected;

  const StatusBar({
    super.key,
    required this.isGpsFix,
    required this.isTrackerOnline,
    required this.isLocalGPSFix,
    required this.isConnected,
  });

  Color _stateColor(TrackerState state) => switch (state) {
        TrackerState.disconnected => const Color(0xFF8F3B3B),
        TrackerState.connecting => const Color(0xFFC99725),
        TrackerState.idle || TrackerState.scanning => const Color(0xFF4A9EFF),
        TrackerState.pairing || TrackerState.tracking =>
          const Color(0xFF2F7D3F),
      };

  @override
  Widget build(BuildContext context) {
    final provider = Provider.of<TrackerProvider>(context);
    final state = provider.state;
    final telemetry = provider.telemetry;
    final age = provider.lastPacketAge;

    return Container(
      color: const Color(0xFF101418),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Wrap (not Row): on a ~400dp phone the fields exceed the width
          // and a Row overflows into the striped banner (on-device finding)
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 4,
            children: [
              Container(
                width: 12,
                height: 12,
                decoration: BoxDecoration(
                    color: _stateColor(state), shape: BoxShape.circle),
              ),
              Text(state.displayName,
                  style: const TextStyle(fontWeight: FontWeight.bold)),
              _field('GS Port', provider.selectedPort ?? '—'),
              _field('GS UID', provider.groundStationUid ?? '—'),
              _field('Remote', provider.selectedRemoteUID ?? '—'),
              _field('RSSI',
                  telemetry != null ? '${telemetry.rssi} dBm' : '—'),
              _field('Packet Age',
                  age != null ? '${age.toStringAsFixed(1)} s' : '—'),
            ],
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 12,
            runSpacing: 4,
            children: [
              StatusIndicator(
                  value: isGpsFix,
                  activeText: 'Tracker GPS Fix',
                  inactiveText: 'No Tracker Fix'),
              StatusIndicator(
                  value: isTrackerOnline,
                  activeText: 'Tracker Online',
                  inactiveText: 'Tracker Offline'),
              StatusIndicator(
                  value: isLocalGPSFix,
                  activeText: 'Local GPS Fix',
                  inactiveText: 'No Local GPS'),
              StatusIndicator(
                  value: isConnected,
                  activeText: 'GS Connected',
                  inactiveText: 'GS Disconnected'),
            ],
          ),
        ],
      ),
    );
  }

  Widget _field(String label, String value) => Padding(
        padding: const EdgeInsets.only(right: 20),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Text('$label: ',
              style: const TextStyle(color: Colors.white54, fontSize: 12)),
          Text(value, style: const TextStyle(fontSize: 12)),
        ]),
      );
}
