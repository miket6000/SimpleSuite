import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_map_cache/flutter_map_cache.dart';
import 'package:http_cache_file_store/http_cache_file_store.dart';
import 'package:latlong2/latlong.dart';
import 'package:path_provider/path_provider.dart';

import '../models/gps_fix.dart';
import '../models/tracker_colors.dart';
import 'map/bearing_overlay.dart';
import 'map/info_overlay.dart';
import 'map/map_center_buttons.dart';
import 'map/map_layer_selector.dart';
import 'map/map_marker.dart';

/// The NZ Rocketry Association launch field (Kneebone Rd, Orini — the
/// Taupiri site): the map's fallback view when the tracker registry has
/// no positioned record at all.
const ({double latitude, double longitude}) nzraLaunchField = (
  latitude: -37.5553827,
  longitude: 175.2427935,
);

enum MapLayer {
  satellite('Satellite',
      'https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}'),
  openStreetMap('OSM', 'https://tile.openstreetmap.org/{z}/{x}/{y}.png'),
  terrain('Terrain',
      'https://server.arcgisonline.com/ArcGIS/rest/services/World_Topo_Map/MapServer/tile/{z}/{y}/{x}');

  final String label;
  final String urlTemplate;

  const MapLayer(this.label, this.urlTemplate);
}

// Session-level layer memory: the user's pick survives widget recreation
// (tab swipes, telemetry-driven rebuilds) but resets on app restart, where
// the default applies again.
MapLayer _sessionMapLayer = MapLayer.satellite;

class LiveMapWidget extends StatefulWidget {
  final double? latitude;
  final double? longitude;
  final double? trackerAltitude;
  final String? trackerLabel;

  /// The selected tracker's assigned colour (the registry's palette id
  /// resolved), used for its live pin — icon, label box and the
  /// jump-to-tracker button. Null keeps the default ([TrackerColors
  /// .defaultColor]); the ground station and the grey lost/unknown pins
  /// are unaffected.
  final Color? trackerColor;
  final double? localLatitude;
  final double? localLongitude;
  final double? localAltitude;
  final String? localLabel;
  final int? trackerRssi;
  final double? trackerVerticalVelocity;

  /// Test seam: when set, the map uses this provider directly instead of
  /// waiting for the async [CachedTileProvider] (which needs path_provider
  /// and the network). Always null in production.
  final TileProvider? tileProviderOverride;

  /// The tracker registry's fallback view (the newest positioned record,
  /// tracker before ground station) — the map centres here when nothing
  /// is live. Null falls back to the NZRA launch field.
  final ({double latitude, double longitude})? fallbackCenter;

  /// A positioned registry record that is not otherwise on the map (its
  /// tracker is neither the live selection nor the ground station):
  /// rendered as a grey pin so already-seen trackers keep their place.
  final ({double latitude, double longitude, String? label})? fallbackPin;

  /// The selected tracker's last known position (from the registry), used
  /// when the live fix is gone — out of range, flat battery, or the
  /// ground station unplugged. Rendered grey; a null/invalid position
  /// shows nothing.
  final double? lastKnownTrackerLatitude;
  final double? lastKnownTrackerLongitude;

  /// The ground station's last known position, same rules as the
  /// tracker's.
  final double? lastKnownLocalLatitude;
  final double? lastKnownLocalLongitude;

  const LiveMapWidget({
    super.key,
    required this.latitude,
    required this.longitude,
    this.trackerAltitude,
    this.trackerLabel,
    this.trackerColor,
    this.localLatitude,
    this.localLongitude,
    this.localAltitude,
    this.localLabel,
    this.trackerRssi,
    this.trackerVerticalVelocity,
    this.tileProviderOverride,
    this.fallbackCenter,
    this.fallbackPin,
    this.lastKnownTrackerLatitude,
    this.lastKnownTrackerLongitude,
    this.lastKnownLocalLatitude,
    this.lastKnownLocalLongitude,
  });

  @override
  State<LiveMapWidget> createState() => _LiveMapWidgetState();
}

class _LiveMapWidgetState extends State<LiveMapWidget> {
  late final MapController _mapController;
  MapLayer _selectedLayer = _sessionMapLayer;
  // Null when a [LiveMapWidget.tileProviderOverride] is injected (tests);
  // otherwise completes with the file-caching tile provider.
  late final Future<CachedTileProvider>? _tileProviderFuture;
  // Failed-tile load retry bookkeeping, keyed by tile-image identity.
  final Expando<int> _tileLoadAttempts = Expando<int>();
  // Java MapView parity: auto-center ONCE on the first fix (prefers the
  // local ground-station fix), then the user stays in control.
  bool _autoCentered = false;

  @override
  void initState() {
    super.initState();
    _mapController = MapController();
    // Initialize the file-based cache store for offline tile support
    _tileProviderFuture =
        widget.tileProviderOverride != null ? null : _initializeTileProvider();
  }

  @override
  void didUpdateWidget(covariant LiveMapWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_autoCentered) {
      // Prefer the ground station, as before — but a fix with non-null yet
      // invalid coordinates (0,0 before the first lock) must not hijack the
      // camera. Wait for a real position instead.
      final LatLng? center =
          isValidMapPosition(widget.localLatitude, widget.localLongitude)
              ? LatLng(widget.localLatitude!, widget.localLongitude!)
              : isValidMapPosition(widget.latitude, widget.longitude)
                  ? LatLng(widget.latitude!, widget.longitude!)
                  : null;
      if (center != null) {
        _autoCentered = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _mapController.move(center, 16);
        });
      }
    }
  }

  Future<CachedTileProvider> _initializeTileProvider() async {
    final cacheDir = await getTemporaryDirectory();
    final store = FileCacheStore('${cacheDir.path}/flutter_map_tiles');
    return CachedTileProvider(
      store: store,
      maxStale: const Duration(days: 30),
    );
  }

  @override
  void dispose() {
    _mapController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // A connected-but-unlocked tracker still reports non-null lat/lon (0,0
    // from the zeroed GpsPacket_t). Only real coordinates count as a live
    // fix; otherwise the fallback below would be skipped and the map would
    // centre on grey ocean tiles until the first genuine lock.
    final hasRemote = isValidMapPosition(widget.latitude, widget.longitude);
    final hasLocal =
        isValidMapPosition(widget.localLatitude, widget.localLongitude);
    // Last known positions from the registry: used when the live fix is
    // gone (out of range, flat battery, ground station unplugged) so a
    // lost tracker keeps its place on the map.
    final hasLastKnownTracker = !hasRemote &&
        isValidMapPosition(
            widget.lastKnownTrackerLatitude, widget.lastKnownTrackerLongitude);
    final hasLastKnownLocal = !hasLocal &&
        isValidMapPosition(
            widget.lastKnownLocalLatitude, widget.lastKnownLocalLongitude);

    // No live fix: fall back to the registry's newest positioned record
    // (tracker before ground station), or the NZRA launch field if the
    // registry has no positioned record at all.
    final LatLng mapCenter;
    if (hasLocal) {
      mapCenter = LatLng(widget.localLatitude!, widget.localLongitude!);
    } else if (hasRemote) {
      mapCenter = LatLng(widget.latitude!, widget.longitude!);
    } else {
      final record = widget.fallbackCenter;
      mapCenter = record != null
          ? LatLng(record.latitude, record.longitude)
          : LatLng(nzraLaunchField.latitude, nzraLaunchField.longitude);
    }

    // Resolve the tracker colour once: the pin and the jump button must
    // always agree (the default applies when nothing is assigned).
    final trackerColor = widget.trackerColor ?? TrackerColors.defaultColor;

    // Build markers — ground station first (behind), remote tracker last (on top)
    final List<Marker> markers = [
      if (hasLocal)
        MapMarker.build(
          point: LatLng(widget.localLatitude!, widget.localLongitude!),
          color: Colors.blue,
          label: widget.localLabel,
        ),
      if (hasRemote)
        MapMarker.build(
          point: LatLng(widget.latitude!, widget.longitude!),
          // The tracker's assigned colour, or the palette-Red default.
          color: trackerColor,
          label: widget.trackerLabel,
        ),
      // Lost tracker / ground station: grey last-known pins from the
      // registry. They are replaced by the live pins as soon as a real
      // fix arrives again.
      if (hasLastKnownTracker)
        MapMarker.build(
          point: LatLng(widget.lastKnownTrackerLatitude!,
              widget.lastKnownTrackerLongitude!),
          color: Colors.grey,
          label: widget.trackerLabel,
        ),
      if (hasLastKnownLocal)
        MapMarker.build(
          point: LatLng(
              widget.lastKnownLocalLatitude!, widget.lastKnownLocalLongitude!),
          color: Colors.grey,
          label: widget.localLabel,
        ),
      // Another registry record that is neither the live selection nor
      // the ground station (e.g. a tracker heard on a channel-audit
      // sweep): its last known place, visible whether or not something
      // else is live, so an already-seen tracker is not forgotten.
      if (widget.fallbackPin != null &&
          !hasLastKnownTracker &&
          !hasLastKnownLocal)
        MapMarker.build(
          point: LatLng(
              widget.fallbackPin!.latitude, widget.fallbackPin!.longitude),
          color: Colors.grey,
          label: widget.fallbackPin!.label,
        )
      // Registry empty of positions: the NZRA field marks the default
      // view, as before the registry existed.
      else if (widget.fallbackCenter == null &&
          !hasRemote &&
          !hasLocal &&
          !hasLastKnownTracker &&
          !hasLastKnownLocal)
        MapMarker.build(
          point: mapCenter,
          color: Colors.grey,
          label: 'NZRA Field',
        ),
    ];

    final LatLng? remotePosition =
        hasRemote ? LatLng(widget.latitude!, widget.longitude!) : null;
    final LatLng? localPosition =
        hasLocal ? LatLng(widget.localLatitude!, widget.localLongitude!) : null;
    // The grey jump button: when nothing is live it targets the fallback
    // view; when the ground station is live but the tracker is lost it
    // targets the tracker's last known position instead.
    final noLiveFix = !hasRemote && !hasLocal;
    final LatLng? stalePosition = noLiveFix
        ? mapCenter
        : hasLastKnownTracker
            ? LatLng(widget.lastKnownTrackerLatitude!,
                widget.lastKnownTrackerLongitude!)
            : null;

    // Format vertical velocity
    String vsValue;
    if (widget.trackerVerticalVelocity != null) {
      final v = widget.trackerVerticalVelocity!;
      final sign = v > 0 ? '+' : (v < 0 ? '−' : '');
      vsValue = '$sign${v.abs().toStringAsFixed(1)} m/s';
    } else {
      vsValue = '—';
    }

    // Format RSSI
    String rssiValue =
        widget.trackerRssi != null ? '${widget.trackerRssi} dBm' : '—';

    // The tile provider is created asynchronously (file cache init). Do NOT
    // build the FlutterMap before it is ready: a TileLayer created with a
    // fallback provider keeps its already-created tiles bound to that
    // fallback, and TileLayer does not reload tiles when the provider
    // changes — tiles that failed on the fallback are never retried, which
    // left the map blank after recreation until the user changed zoom.
    final Widget mapChild;
    if (widget.tileProviderOverride != null) {
      mapChild = _buildMap(
        widget.tileProviderOverride!,
        mapCenter: mapCenter,
        markers: markers,
      );
    } else {
      mapChild = FutureBuilder<CachedTileProvider>(
        future: _tileProviderFuture,
        builder: (context, snapshot) {
          if (!snapshot.hasData) return const SizedBox.expand();
          return _buildMap(
            snapshot.data!,
            mapCenter: mapCenter,
            markers: markers,
          );
        },
      );
    }

    return SizedBox.expand(
      child: Stack(
        children: [
          mapChild,
          MapLayerSelector(
            key: const ValueKey('map-layer-selector'),
            selectedLayer: _selectedLayer,
            onSelected: (layer) => setState(() {
              _selectedLayer = layer;
              _sessionMapLayer = layer;
            }),
          ),
          MapCenterButtons(
            key: const ValueKey('map-center-buttons'),
            remotePosition: remotePosition,
            localPosition: localPosition,
            stalePosition: stalePosition,
            trackerColor: trackerColor,
            mapController: _mapController,
          ),
          if (hasRemote && hasLocal)
            Positioned(
              key: const ValueKey('bearing-overlay'),
              top: 8,
              left: 8,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  BearingOverlay(
                    localLatitude: widget.localLatitude,
                    localLongitude: widget.localLongitude,
                    remoteLatitude: widget.latitude,
                    remoteLongitude: widget.longitude,
                    localAltitude: widget.localAltitude,
                    remoteAltitude: widget.trackerAltitude,
                  ),
                  if (hasRemote) ...[
                    const SizedBox(height: 8),
                    InfoOverlay(
                      label: 'V/S:',
                      value: vsValue,
                    ),
                    const SizedBox(height: 8),
                    InfoOverlay(
                      label: 'RSSI:',
                      value: rssiValue,
                    ),
                    const SizedBox(height: 8),
                    // Altitude delta overlay
                    InfoOverlay(
                      label: 'Alt:',
                      value: () {
                        if (widget.trackerAltitude != null &&
                            widget.localAltitude != null) {
                          final diff =
                              widget.trackerAltitude! - widget.localAltitude!;
                          final sign = diff > 0 ? '+' : (diff < 0 ? '−' : '');
                          return '$sign${diff.abs().toStringAsFixed(1)} m';
                        } else {
                          return '—';
                        }
                      }(),
                    ),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }

  /// The map itself. [tileProvider] is always the final provider — the
  /// TileLayer is never created with a placeholder provider and then
  /// swapped (see the comment at the mapChild construction above).
  Widget _buildMap(
    TileProvider tileProvider, {
    required LatLng mapCenter,
    required List<Marker> markers,
  }) {
    return FlutterMap(
      mapController: _mapController,
      options: MapOptions(
        initialCenter: mapCenter,
        initialZoom: 16,
        minZoom: 1,
        maxZoom: 19,
        interactionOptions: const InteractionOptions(
          flags: InteractiveFlag.all & ~InteractiveFlag.rotate,
          enableMultiFingerGestureRace: false,
        ),
        onPositionChanged: (MapPosition position, bool hasGesture) {},
      ),
      children: [
        TileLayer(
          urlTemplate: _selectedLayer.urlTemplate,
          userAgentPackageName: 'com.example.gps_tracker',
          maxNativeZoom: 18,
          subdomains: const ['a', 'b', 'c'],
          tileProvider: tileProvider,
          // Failed tiles stay invisible (no errorImage) and are never
          // reloaded by flutter_map itself — only a camera movement
          // triggers fresh loads. Retry transient failures a few times so
          // the map self-heals after e.g. a temporary network outage.
          errorTileCallback: _onTileLoadError,
        ),
        MarkerLayer(markers: markers),
      ],
    );
  }

  static const _maxTileLoadAttempts = 3;

  void _onTileLoadError(TileImage tile, Object error, StackTrace? stackTrace) {
    final attempts = (_tileLoadAttempts[tile] ?? 0) + 1;
    _tileLoadAttempts[tile] = attempts;
    if (attempts >= _maxTileLoadAttempts) return;

    Timer(const Duration(seconds: 3), () {
      // Skip if the tile has been unloaded/pruned in the meantime.
      if (tile.cancelLoading.isCompleted) return;
      // Errored image completers stay in Flutter's image cache (the tile's
      // listener is still attached), so re-resolving would hand back the
      // same failed completer. Evict first so load() starts a fresh fetch.
      PaintingBinding.instance.imageCache.evict(tile.imageProvider);
      tile.load();
    });
  }
}
