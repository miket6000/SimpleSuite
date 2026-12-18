import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../models/gps_fix.dart';
import '../providers/tracker_provider.dart';
import '../widgets/live_map_widget.dart';
import '../widgets/location_qr_widget.dart';
import '../widgets/map/last_gnss_lock_store.dart';

// Session-level last-lock memory: instantly available across tab swipes
// (MapScreen recreation); the disk record feeds the app's first open.
({double latitude, double longitude})? _sessionLastGnssLock;
bool _sessionLockLoaded = false;

class MapScreen extends StatefulWidget {
  const MapScreen({super.key});

  @override
  MapScreenState createState() => MapScreenState();
}

class MapScreenState extends State<MapScreen>
    with AutomaticKeepAliveClientMixin {
  final LastGnssLockStore _lockStore = LastGnssLockStore();

  @override
  bool get wantKeepAlive => true;

  TrackerProvider? _provider;
  ({double latitude, double longitude})? _lastLock = _sessionLastGnssLock;
  bool _lockLoaded = _sessionLockLoaded;
  // Throttle disk writes: only persist when the position moved ~10 m
  // (1e-4 deg), sparing the flash from per-telemetry-tick writes.
  ({double latitude, double longitude})? _lastWritten;

  @override
  void initState() {
    super.initState();
    _provider = context.read<TrackerProvider>();
    _provider!.addListener(_onTelemetry);
    if (!_lockLoaded) {
      _lockStore.load().then((record) {
        if (!mounted) return;
        setState(() {
          _sessionLastGnssLock = record;
          _sessionLockLoaded = true;
          _lastLock = record;
          _lockLoaded = true;
        });
      });
    }
  }

  @override
  void dispose() {
    _provider?.removeListener(_onTelemetry);
    super.dispose();
  }

  void _onTelemetry() {
    final telemetry = _provider?.telemetry;
    final lock = lockPositionFrom(telemetry?.remoteFix, telemetry?.localFix);
    if (lock == null) return;
    _lastLock = lock;
    _sessionLastGnssLock = lock;
    final last = _lastWritten;
    if (last == null ||
        (lock.latitude - last.latitude).abs() > 1e-4 ||
        (lock.longitude - last.longitude).abs() > 1e-4) {
      _lastWritten = lock;
      _lockStore.save(lock.latitude, lock.longitude);
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context); // required by AutomaticKeepAliveClientMixin
    final provider = Provider.of<TrackerProvider>(context);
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

    // While the persisted lock record loads (first map open only) show
    // nothing — building the map before the record arrives would centre it
    // on the default field and stay there (initialCenter applies once).
    if (!_lockLoaded) return const SizedBox.shrink();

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
            localLatitude: localFix?.latitude,
            localLongitude: localFix?.longitude,
            localAltitude: localFix?.altitude,
            localLabel: 'Ground Station',
            trackerRssi: telemetry?.rssi,
            trackerVerticalVelocity: telemetry?.verticalVelocity,
            lastGnssLock: _lastLock,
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
                    latitude: liveRemoteFix?.latitude,
                    longitude: liveRemoteFix?.longitude,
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
