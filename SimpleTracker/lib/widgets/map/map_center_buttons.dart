import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../../models/tracker_colors.dart';

/// Floating action buttons for centering the map on the remote tracker
/// and/or the local ground station. With no live fix, [stalePosition] is the
/// fallback view (last GNSS lock / NZRA field) and gets a grey jump button.
class MapCenterButtons extends StatelessWidget {
  final LatLng? remotePosition;
  final LatLng? localPosition;
  final LatLng? stalePosition;
  final MapController mapController;

  /// The selected tracker's assigned colour — the tracker jump button
  /// follows the pin. Null keeps the default red.
  final Color? trackerColor;

  const MapCenterButtons({
    super.key,
    this.remotePosition,
    this.localPosition,
    this.stalePosition,
    required this.mapController,
    this.trackerColor,
  });

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        // Center on remote tracker (bottom-left)
        if (remotePosition != null)
          Positioned(
            bottom: 16,
            left: 16,
            child: FloatingActionButton.small(
              onPressed: () {
                mapController.move(remotePosition!, mapController.camera.zoom);
              },
              backgroundColor: trackerColor ?? TrackerColors.defaultColor,
              child:
                  const Icon(Icons.location_on, color: Colors.white, size: 20),
            ),
          ),
        // Center on ground station (bottom, offset right)
        if (localPosition != null)
          Positioned(
            bottom: 16,
            left: 80,
            child: FloatingActionButton.small(
              onPressed: () {
                mapController.move(localPosition!, mapController.camera.zoom);
              },
              backgroundColor: Colors.blue,
              child:
                  const Icon(Icons.location_on, color: Colors.white, size: 20),
            ),
          ),
        // Center on the stale fallback pin (same slot as the tracker's
        // button — only one of them is ever present).
        if (stalePosition != null)
          Positioned(
            bottom: 16,
            left: 16,
            child: FloatingActionButton.small(
              onPressed: () {
                mapController.move(stalePosition!, mapController.camera.zoom);
              },
              backgroundColor: Colors.grey,
              child:
                  const Icon(Icons.location_on, color: Colors.white, size: 20),
            ),
          ),
      ],
    );
  }
}
