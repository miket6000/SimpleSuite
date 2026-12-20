import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../models/gps_fix.dart';
import '../providers/tracker_provider.dart';
import '../providers/tracker_registry.dart';
import '../widgets/live_map_widget.dart';
import '../widgets/location_qr_widget.dart';

/// The map tab.
///
/// The tracker's position is no longer lost when it goes out of range,
/// flattens its battery, or the ground station is unplugged: the
/// provider's [TrackerRegistry] keeps every tracker it has seen — uid,
/// channel, name, when last heard and the last known position — and this
/// screen renders the selected tracker (and the ground station) from the
/// registry whenever its live fix is missing.
class MapScreen extends StatefulWidget {
  const MapScreen({super.key});

  @override
  MapScreenState createState() => MapScreenState();
}

class MapScreenState extends State<MapScreen>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  TrackerProvider? _provider;
  TrackerRegistry? _registry;

  @override
  void initState() {
    super.initState();
    _provider = context.read<TrackerProvider>();
    _registry = _provider!.registry;
    // Provider notifications cover the live telemetry cadence; registry
    // notifications (a rename from the Overview, a new sighting during a
    // scan) must repaint the last-known markers too.
    _registry!.addListener(_onRegistryChanged);
  }

  @override
  void dispose() {
    _registry?.removeListener(_onRegistryChanged);
    super.dispose();
  }

  void _onRegistryChanged() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    super.build(context); // required by AutomaticKeepAliveClientMixin
    final provider = Provider.of<TrackerProvider>(context);
    final registry = provider.registry;
    final telemetry = provider.telemetry;
    final remoteFix = telemetry?.remoteFix;
    // A tracker that is connected but has not locked yet still reports a
    // fix object, with zeroed lat/lon. Don't hand that to the map or the
    // tracking QR as if it were a live position.
    final liveRemoteFix =
        isValidMapPosition(remoteFix?.latitude, remoteFix?.longitude)
            ? remoteFix
            : null;
    final localFix = telemetry?.localFix;
    final hasLiveLocal = localFix?.hasValidPosition == true;

    // Last known positions from the registry — what keeps a lost tracker
    // (and an unplugged ground station) on the map. The ground station's
    // record is found by its flag, not by [provider.groundStationUid]:
    // that uid is gone the instant the station disconnects — the exact
    // moment the last-known marker must appear.
    final selectedRecord = registry.recordFor(provider.selectedRemoteUID);
    final gsRecord = registry.groundStationRecord();
    final lastKnownTracker =
        liveRemoteFix == null && selectedRecord?.hasPosition == true
            ? selectedRecord
            : null;
    final lastKnownLocal =
        !hasLiveLocal && gsRecord?.hasPosition == true ? gsRecord : null;

    // The registry's fallback view (newest positioned record, tracker
    // before ground station) centres the map before any fix arrives —
    // even from a previous run. A record that is not already rendered as
    // the live/last-known tracker or the ground station additionally
    // keeps a grey pin of its own (already-seen trackers stay visible).
    final fallbackRecord = registry.fallbackRecord();
    final fallbackRecordIsGs = fallbackRecord?.isGroundStation == true;
    final fallbackPin = fallbackRecord != null &&
            fallbackRecord.uid != provider.selectedRemoteUID &&
            !fallbackRecordIsGs
        ? (
            latitude: fallbackRecord.lastLatitude!,
            longitude: fallbackRecord.lastLongitude!,
            label: provider.displayNameFor(fallbackRecord.uid),
          )
        : null;

    // While the registry loads (first map open only) show nothing —
    // building the map before the record arrives would centre it on the
    // default field and stay there (initialCenter applies once).
    if (!registry.loaded) return const SizedBox.shrink();

    // The QR panel is a navigation aid: when the tracker is lost, its
    // last known position is what you want to walk/drive to.
    final double? qrLatitude =
        liveRemoteFix?.latitude ?? lastKnownTracker?.lastLatitude;
    final double? qrLongitude =
        liveRemoteFix?.longitude ?? lastKnownTracker?.lastLongitude;

    return Scaffold(
      // Edge-to-edge map: no SafeArea or outer padding, the map fills the
      // entire tab area (status bar/notch included — it's just map imagery).
      body: LayoutBuilder(builder: (context, constraints) {
        final wide = constraints.maxWidth >= 700;
        final map = Expanded(
          child: LiveMapWidget(
            latitude: liveRemoteFix?.latitude,
            longitude: liveRemoteFix?.longitude,
            trackerAltitude: liveRemoteFix?.altitude,
            trackerLabel: provider.displayNameFor(provider.selectedRemoteUID),
            trackerColor: provider.trackerColorFor(provider.selectedRemoteUID),
            localLatitude: localFix?.latitude,
            localLongitude: localFix?.longitude,
            localAltitude: localFix?.altitude,
            localLabel: 'Ground Station',
            trackerRssi: telemetry?.rssi,
            trackerVerticalVelocity: telemetry?.verticalVelocity,
            lastKnownTrackerLatitude: lastKnownTracker?.lastLatitude,
            lastKnownTrackerLongitude: lastKnownTracker?.lastLongitude,
            lastKnownLocalLatitude: lastKnownLocal?.lastLatitude,
            lastKnownLocalLongitude: lastKnownLocal?.lastLongitude,
            fallbackCenter: fallbackRecord == null
                ? null
                : (
                    latitude: fallbackRecord.lastLatitude!,
                    longitude: fallbackRecord.lastLongitude!,
                  ),
            fallbackPin: fallbackPin,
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
                    latitude: qrLatitude,
                    longitude: qrLongitude,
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
    );
  }
}
