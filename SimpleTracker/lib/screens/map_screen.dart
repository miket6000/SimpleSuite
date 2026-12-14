import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../providers/tracker_provider.dart';
import '../widgets/live_map_widget.dart';
import '../widgets/location_qr_widget.dart';

class MapScreen extends StatefulWidget {
  const MapScreen({super.key});

  @override
  MapScreenState createState() => MapScreenState();
}

class MapScreenState extends State<MapScreen>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context); // required by AutomaticKeepAliveClientMixin
    final provider = Provider.of<TrackerProvider>(context);
  final telemetry = provider.telemetry;
  final remoteFix = telemetry?.remoteFix;
  final localFix = telemetry?.localFix;

    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16.0),
          child: LayoutBuilder(builder: (context, constraints) {
            final wide = constraints.maxWidth >= 700;
            final map = Expanded(
              child: LiveMapWidget(
                latitude: remoteFix?.latitude,
                longitude: remoteFix?.longitude,
                trackerAltitude: remoteFix?.altitude,
                trackerLabel: provider.selectedRemoteUID,
                localLatitude: localFix?.latitude,
                localLongitude: localFix?.longitude,
                localAltitude: localFix?.altitude,
                localLabel: 'Ground Station',
                trackerRssi: telemetry?.rssi,
                trackerVerticalVelocity: telemetry?.verticalVelocity,
              ),
            );
            // Java MapView parity: a right-side "Tracking Link" QR panel
            // (open-in-browser); tucked away on narrow displays.
            final qrPanel = SizedBox(
              width: 216,
              child: Card(
                color: const Color(0xFF161B20),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      const Text('Tracking Link',
                          style: TextStyle(fontWeight: FontWeight.bold)),
                      const SizedBox(height: 8),
                      LocationQrWidget(
                        latitude: remoteFix?.latitude,
                        longitude: remoteFix?.longitude,
                      ),
                      const SizedBox(height: 4),
                      const Text(
                        'Tap the QR to open the tracker position in the browser',
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 11, color: Colors.white54),
                      ),
                    ],
                  ),
                ),
              ),
            );
            return wide
                ? Row(children: [map, const SizedBox(width: 12), qrPanel])
                : Column(children: [map]);
          }),
        ),
      ),
    );
  }
}
