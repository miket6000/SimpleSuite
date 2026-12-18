import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_map_cache/flutter_map_cache.dart';
import 'package:http_cache_file_store/http_cache_file_store.dart';
import 'package:latlong2/latlong.dart';
import 'package:path_provider/path_provider.dart';

import 'map/bearing_overlay.dart';
import 'map/info_overlay.dart';
import 'map/last_gnss_lock_store.dart';
import 'map/map_center_buttons.dart';
import 'map/map_layer_selector.dart';
import 'map/map_marker.dart';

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

  /// Last recorded GNSS-lock position (this or a previous run). Used as the
  /// map's fallback view when no live fix exists; null falls back to the
  /// NZRA launch field.
  final ({double latitude, double longitude})? lastGnssLock;

  const LiveMapWidget({
    super.key,
    required this.latitude,
    required this.longitude,
    this.trackerAltitude,
    this.trackerLabel,
    this.localLatitude,
    this.localLongitude,
    this.localAltitude,
    this.localLabel,
    this.trackerRssi,
    this.trackerVerticalVelocity,
    this.tileProviderOverride,
    this.lastGnssLock,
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
      final lat = widget.localLatitude ?? widget.latitude;
      final lon = widget.localLongitude ?? widget.longitude;
      if (lat != null && lon != null) {
        _autoCentered = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _mapController.move(LatLng(lat, lon), 16);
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
    final hasRemote = widget.latitude != null && widget.longitude != null;
    final hasLocal =
        widget.localLatitude != null && widget.localLongitude != null;

    // No live fix: fall back to the last recorded GNSS lock (this or a
    // previous run), or the NZRA launch field if there is no record. The
    // map still renders (offline tiles cover the fallback areas) with a
    // small notice; when a fix arrives, the one-shot auto-center below
    // takes the camera to it.
    final bool noLiveFix = !hasRemote && !hasLocal;
    final LatLng mapCenter;
    if (hasLocal) {
      mapCenter = LatLng(widget.localLatitude!, widget.localLongitude!);
    } else if (hasRemote) {
      mapCenter = LatLng(widget.latitude!, widget.longitude!);
    } else {
      final record = widget.lastGnssLock;
      mapCenter = record != null
          ? LatLng(record.latitude, record.longitude)
          : LatLng(nzraLaunchField.latitude, nzraLaunchField.longitude);
    }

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
          color: Colors.red,
          label: widget.trackerLabel,
        ),
    ];

    final LatLng? remotePosition =
        hasRemote ? LatLng(widget.latitude!, widget.longitude!) : null;
    final LatLng? localPosition =
        hasLocal ? LatLng(widget.localLatitude!, widget.localLongitude!) : null;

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
            mapController: _mapController,
          ),
          if (noLiveFix)
            Positioned(
              key: const ValueKey('map-no-fix-notice'),
              top: 8,
              left: 0,
              right: 0,
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 56),
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.55),
                      borderRadius: BorderRadius.circular(8),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.2),
                          blurRadius: 4,
                        ),
                      ],
                    ),
                    child: Text(
                      widget.lastGnssLock != null
                          ? 'No live position — showing last GNSS lock'
                          : 'No position on record — NZ Rocketry Association field',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 12,
                        color: Colors.white70,
                        fontStyle: FontStyle.italic,
                      ),
                    ),
                  ),
                ),
              ),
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
