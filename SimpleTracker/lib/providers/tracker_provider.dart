import 'dart:async';
import 'dart:collection';
import 'dart:io' show File;

import 'package:flutter/foundation.dart';

import '../logic/telemetry_tracker.dart';
import '../logic/v2/v2_events.dart';
import '../logic/v2/v2_protocol.dart';
import '../models/app_state.dart';
import '../models/lora_config.dart';
import '../models/setting.dart';
import '../models/telemetry_model.dart';
import '../services/ground_station_service.dart';
import '../services/logging_service.dart';
import '../services/serial_transport.dart';
import '../services/settings_service.dart';

/// Central application state machine (Java `TrackerProvider` parity):
/// owns the [TrackerState], delegates all serial work to the V2
/// [GroundStationService], and renders device events:
///
/// DISCOVER → merge EVT_DISCOVERED → EVT_DISCOVERY_DONE re-arms the
/// window (continuous scan until stopScan/selection clears the flag);
/// SUBSCRIBE AUTO_PAIR → PAIRING until EVT_PAIR_STATUS; steady
/// EVT_TELEMETRY; EVT_OFFLINE → stale row; EVT_OVERFLOW → log + resync cue.
///
/// Scope decisions carried over from the Java reference (its entry gate):
/// the v1 channel sweep is dropped (D1); channel choice keeps the
/// reserved-channels bookkeeping; the local GPS fix streams via SUBSCRIBE
/// flags bit 1 (LOCAL_FIX_STREAM) behind the uid=0 pseudo-row.
class TrackerProvider extends ChangeNotifier {
  static const _portScanInterval = Duration(milliseconds: 2000);
  static const _uiRefreshInterval = Duration(milliseconds: 1000);
  static const _voltageInterval = Duration(milliseconds: 30000);
  // Pair status is device-driven (spec §5.4: EVT_PAIR_STATUS ≤ 8 s). Like
  // the Java reference, the provider does not time it out itself — the
  // first EVT_TELEMETRY for the selected uid confirms the pair instead.

  // Services
  final LoggingService _log;
  late final GroundStationService _gs;
  late final V2SettingsService _settings;
  final TelemetryTracker _tracker = TelemetryTracker();

  // State
  TrackerState _state = TrackerState.disconnected;
  String? _selectedPort;
  List<String> _availablePorts = [];
  Map<String, DiscoveredDevice> _discoveredDevices = {};
  String? _selectedRemoteUID;
  int _caps = 0;

  /// Channels PAIR'd to a device this session (channel index → uid).
  final SplayTreeMap<int, String> _reservedChannels = SplayTreeMap();
  int _nextChannelIndex = 1;

  Timer? _portScanTimer;
  Timer? _uiRefreshTimer;
  Timer? _voltageTimer;
  bool _connectInProgress = false;
  bool _discoverActive = false;
  bool _disposed = false;

  TrackerProvider({SerialTransport? transport})
      : _log = LoggingService() {
    _gs = GroundStationService(transport ?? PlatformSerialTransport(), _log);
    _gs.wireTransportEvents();
    _settings = V2SettingsService(_gs, _log);
    _gs.setOnDisconnected(_handleDisconnection);
    _gs.setEventListener(_handleEvent);
    _log.onNewEntry = notifyListeners;
    // Java start(): log init failure must not take the provider down.
    // The completion is asynchronous and may land after dispose() — guard
    // the notification (on-device/harness finding: cross-test zone leaks).
    unawaited(() async {
      try {
        await _log.init();
      } catch (e) {
        debugPrint('Log init failed: $e');
      }
      if (!_disposed) notifyListeners();
    }());

    _startPortScanner();
    _startUiRefreshTimer();
  }

  // ---------------------------------------------------------------------------
  // Public getters
  // ---------------------------------------------------------------------------

  TrackerState get state => _state;
  bool get isConnected =>
      _state != TrackerState.disconnected && _state != TrackerState.connecting;
  bool get isScanning => _state == TrackerState.scanning;
  bool get isPaired => _state == TrackerState.tracking;
  bool get isRemoteOnline => _tracker.isRemoteOnline && isConnected;

  String? get groundStationUid => _gs.groundStationUid;
  int get caps => _caps;
  bool capsHas(int bit) => (_caps & bit) != 0;

  String? get selectedPort => _selectedPort;
  List<String> get availablePorts => List.unmodifiable(_availablePorts);

  /// Devices found by the current/last discovery window (insertion order).
  Map<String, DiscoveredDevice> get discoveredDevices =>
      Map.unmodifiable(_discoveredDevices);
  String? get selectedRemoteUID => _selectedRemoteUID;

  TelemetryModel? get telemetry => _tracker.telemetry;
  bool get remotePacketHasFix => _tracker.lastPacketHadFix;

  /// Seconds since the last remote packet, or null when none received.
  double? get lastPacketAge {
    final t = _tracker.lastRemotePacketTime;
    if (t == null) return null;
    return DateTime.now().difference(t).inMilliseconds / 1000.0;
  }

  List<String> get logs => _log.log;
  String? get logFilePath => _log.currentLogPath;
  Map<String, Setting> get settings => _settings.settings;

  // ---------------------------------------------------------------------------
  // Device events (Java 6.3 renders)
  // ---------------------------------------------------------------------------

  void _handleEvent(DeviceEvent event) {
    if (_disposed) return;
    // One malformed event must not kill the state task.
    try {
      _renderEvent(event.event);
    } catch (e) {
      unawaited(_log.error('Event render failed: $e'));
    }
    notifyListeners();
  }

  void _renderEvent(Object? render) {
    if (render == null) return;
    if (render is DiscoveredEvent) {
      _mergeDevice(render.uid, render.rssi);
      unawaited(
          _log.info('Discovered ${render.uid} (RSSI ${render.rssi})'));
    } else if (render is DiscoveryDoneEvent) {
      if (_discoverActive) {
        // Continuous scan: the DISCOVER window is finite on the device,
        // so a user-initiated scan re-arms it on every EVT_DISCOVERY_DONE
        // and keeps merging rows until the user stops the scan or selects
        // a tracker (both clear _discoverActive).
        unawaited(_log.info(
            'Discovery window closed: ${render.count} device(s) — '
            'rescanning'));
        unawaited(_continueScan());
      } else {
        unawaited(_log.info('Discovery done: ${render.count} device(s)'));
      }
    } else if (render is PairStatusEvent) {
      _handlePairStatus(render.uid, render.statusCode);
    } else if (render is TelemetryEvent) {
      // only the selected (or in-flight pair target) uid renders
      // into the single telemetry slot; a stray device-side row
      // must not flip tiles or "confirm" an unrelated pair
      if (render.uid == _selectedRemoteUID) {
        _tracker.updateRemote(render.fix, render.rssi, render.uid);
        if (_state == TrackerState.pairing) {
          // first telemetry confirms the pair even without EVT_PAIR_STATUS
          _transition(TrackerState.tracking);
          _startVoltageTimer();
        }
      }
    } else if (render is LocalFixEvent) {
      // EVT_LOCAL_FIX decodes to a bare GpsFix (wrapped for typing)
      _tracker.setLocalFix(render.fix);
    } else if (render is VoltageEvent) {
      unawaited(_log.info('Battery ${render.uid}: ${render.mv} mV '
          '(RSSI ${render.rssi})'));
    } else if (render is OfflineEvent) {
      if (render.uid == _selectedRemoteUID) {
        _tracker.markOffline();
        unawaited(_log.info('Tracker ${render.uid} offline '
            '(age ${render.ageSeconds} s)'));
      }
    } else if (render is LoraRxEvent) {
      unawaited(_log.info(
          'LoRa RX from ${render.uid} (${render.len} B)'));
    } else if (render is OverflowEvent) {
      unawaited(_log.warning('Event queue overflow: ${render.dropped} '
          'dropped (last seq ${render.lastEvtSeq}) - resyncing'));
      _tracker.markOffline();
    }
  }

  void _handlePairStatus(String uid, int statusCode) {
    final status = PairStatus.from(statusCode);
    switch (status) {
      case PairStatus.acked:
        unawaited(_log.info('Pair ACKED for $uid'));
        _selectedRemoteUID = uid;
        final d = _discoveredDevices[uid];
        if (d != null) {
          d.isPaired = true;
        }
        _reservedChannels[_nextChannelIndex % 24] = uid;
        _nextChannelIndex++;
        _transition(TrackerState.tracking);
        _startVoltageTimer();
      case PairStatus.timeout:
        unawaited(_log.warning('Pair timed out for $uid'));
        if (_state == TrackerState.pairing) {
          _transition(TrackerState.idle);
        }
      case PairStatus.rejected:
        unawaited(_log.warning('Pair rejected for $uid'));
        if (_state == TrackerState.pairing) {
          _transition(TrackerState.idle);
        }
    }
  }

  // ---------------------------------------------------------------------------
  // Connection
  // ---------------------------------------------------------------------------

  Future<void> connect() async {
    if (_selectedPort == null || _connectInProgress) {
      return;
    }
    _connectInProgress = true;
    try {
      _transition(TrackerState.connecting);

      final uid = await _gs.connect(_selectedPort!);
      if (uid == null) {
        _transition(TrackerState.disconnected);
        return;
      }
      _caps = _gs.caps;

      // GAP L: with CAP_LOCAL_FIX_STREAM the GS's own GPS streams as
      // EVT_LOCAL_FIX behind the uid=0 pseudo-row (spec 4.8 flags
      // bit 1) — this is what feeds the map's local marker and the
      // distance/bearing/elevation tiles.
      if (_gs.capsHas(V2Protocol.capLocalFixStream)) {
        await _log.serial(await _gs.subscribe('00000000', 0x02)
            ? '> SUBSCRIBE uid=0 LOCAL_FIX_STREAM (OK)'
            : '> SUBSCRIBE uid=0 LOCAL_FIX_STREAM rejected');
      }

      await _settings.loadFromDevice();
      // Guard the phantom-IDLE race (G3 gate finding): the transport can
      // drop mid-connect (unplug → transport onDone → markDisconnected),
      // which runs _handleDisconnection synchronously on the byte-handler
      // stack while this continuation is parked. Java's executor made the
      // whole connect body atomic; in Dart, verify the session is still
      // alive before declaring the connect successful.
      if (!_gs.isConnected()) {
        _transition(TrackerState.disconnected);
        return;
      }
      _transition(TrackerState.idle);

      // Re-subscribe the previously tracked device (AUTO_PAIR replays
      // the pair server-side when it is already paired).
      final previous = _selectedRemoteUID;
      if (previous != null &&
          _discoveredDevices.containsKey(previous) &&
          _gs.isConnected()) {
        unawaited(_log.info('Re-subscribing $previous'));
        await selectRemoteUID(previous);
      }
    } catch (e) {
      unawaited(_log.error('Connect error: $e'));
      _transition(TrackerState.disconnected);
    } finally {
      _connectInProgress = false;
    }
  }

  Future<void> disconnect() async {
    _connectInProgress = false;
    _stopVoltageTimer();
    _tracker.resetRemoteTracking();
    await _gs.disconnect();
    _transition(TrackerState.disconnected);
  }

  Future<bool> _autoDetectAndConnect() async {
    try {
      final devices = await _gs.getSimpleTrackerDevices();
      if (devices.length == 1) {
        _selectedPort = devices.first.portName;
        notifyListeners();
        await connect();
        return true;
      }
    } catch (e) {
      unawaited(_log.error('Auto-detect failed: $e'));
    }
    return false;
  }

  void _startPortScanner() {
    _portScanTimer = Timer.periodic(_portScanInterval, (_) => _portScanTick());
  }

  Future<void> _portScanTick() async {
    if (_disposed) return;
    try {
      final currentPorts = await _gs.listPorts();
      final changed = !_listEquals(currentPorts, _availablePorts);
      // A by-id style selection (e.g. /dev/serial/by-id/...) is not in the
      // enumeration list (libserialport lists /dev/ttyACM*); a device file
      // that still exists counts as present (bench finding: the scanner
      // spuriously disconnected by-id sessions every 2 s).
      final selectedStillExists = _selectedPort == null ||
          currentPorts.contains(_selectedPort) ||
          (_selectedPort!.startsWith('/dev/') &&
              File(_selectedPort!).existsSync());
      if (changed || !selectedStillExists) {
        _availablePorts = List.of(currentPorts);
        if (!selectedStillExists) {
          _selectedPort = null;
          if (isConnected) {
            await disconnect();
          }
        }
        notifyListeners();
      }
      if (_state == TrackerState.disconnected && !_connectInProgress) {
        await _autoDetectAndConnect();
      }
    } catch (e) {
      debugPrint('Port scanner error: $e');
    }
  }

  static bool _listEquals(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  void _handleDisconnection() {
    _connectInProgress = false;
    _stopVoltageTimer();
    _discoverActive = false;
    _tracker.resetRemoteTracking();
    _transition(TrackerState.disconnected);
  }

  void _transition(TrackerState newState) {
    if (_disposed || _state == newState) return;
    unawaited(_log.state(_state.name, newState.name));
    _state = newState;
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // Discovery
  // ---------------------------------------------------------------------------

  void clearDiscoveredDevices() {
    _discoveredDevices = {};
    _selectedRemoteUID = null;
    notifyListeners();
  }

  void _mergeDevice(String uid, int rssi) {
    final next = Map<String, DiscoveredDevice>.of(_discoveredDevices);
    final existing = next[uid];
    if (existing != null) {
      existing.rssi = rssi;
    } else {
      next[uid] = DiscoveredDevice(uid: uid, rssi: rssi);
    }
    _discoveredDevices = next;
  }

  Future<void> startScan() async {
    if (!isConnected) {
      return;
    }
    _discoveredDevices = {};
    _transition(TrackerState.scanning);
    _discoverActive = true;
    await _log.serial('> DISCOVER window=6000');
    if (!await _gs.discover()) {
      await _log.error('DISCOVER rejected');
      _discoverActive = false;
      _transition(TrackerState.idle);
    }
  }

  Future<void> stopScan() async {
    _discoverActive = false;
    if (await _gs.discoverCancel()) {
      await _log.serial('> DISCOVER_CANCEL');
    }
    if (_state == TrackerState.scanning) {
      _transition(TrackerState.idle);
    }
  }

  /// Re-arms the discovery window for a continuous scan (the window is
  /// finite on the device, ~6 s). Accumulated rows are kept — each window
  /// merges into the same map. Ends when [_discoverActive] is cleared by
  /// [stopScan]/tracker selection/disconnect, or when the device rejects.
  Future<void> _continueScan() async {
    if (!_discoverActive || !isConnected || _disposed) {
      return;
    }
    // Yield to the event loop between windows: when the transport answers
    // synchronously (tests), DONE → re-arm → DONE must not become an
    // unbroken microtask chain that starves timers.
    await Future<void>.delayed(Duration.zero);
    if (!_discoverActive || !isConnected || _disposed) {
      return;
    }
    await _log.serial('> DISCOVER window=6000 (rescan)');
    if (!await _gs.discover()) {
      await _log.error('DISCOVER re-arm rejected');
      _discoverActive = false;
      if (_state == TrackerState.scanning) {
        _transition(TrackerState.idle);
      }
      return;
    }
    // The scan was stopped (or a tracker selected) while the window was
    // being re-armed: cancel the just-started window so it cannot
    // outlive the scan and keep the radio busy.
    if (!_discoverActive && isConnected) {
      if (await _gs.discoverCancel()) {
        await _log.serial('> DISCOVER_CANCEL');
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Subscribe / pair
  // ---------------------------------------------------------------------------

  Future<void> selectRemoteUID(String? uid) async {
    if (uid != null && !_discoveredDevices.containsKey(uid)) {
      return;
    }
    final previous = _selectedRemoteUID;
    if (uid == null && previous != null && isConnected) {
      // unsubscribe the device-side row BEFORE dropping the local
      // reference (a null-row unsubscribe must not wedge the state task)
      await _gs.unsubscribe(previous);
    }
    _selectedRemoteUID = uid;
    notifyListeners();

    if (uid != null && isConnected) {
      if (_discoverActive) {
        // Selecting a tracker ends the scan: cancel the device-side
        // window first so the continuous rescan cannot fire a fresh
        // DISCOVER behind the pairing exchange on the same radio.
        _discoverActive = false;
        if (await _gs.discoverCancel()) {
          await _log.serial('> DISCOVER_CANCEL');
        }
      }
      _stopVoltageTimer();
      _transition(TrackerState.pairing);
      // SUBSCRIBE AUTO_PAIR: the firmware pairs (air round trip
      // ≤ 8 s) and streams EVT_PAIR_STATUS; telemetry confirms.
      if (!await _gs.subscribe(uid, 0x01)) {
        await _log.error('SUBSCRIBE rejected for $uid');
        _transition(TrackerState.idle);
      }
      // EVT_PAIR_STATUS / EVT_TELEMETRY renders complete the flow.
      await _log.serial('> SUBSCRIBE $uid AUTO_PAIR (awaiting status)');
    } else if (uid == null && isConnected) {
      _stopVoltageTimer();
      _tracker.resetRemoteTracking();
      _transition(TrackerState.idle);
    }
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // Voltage
  // ---------------------------------------------------------------------------

  void _startVoltageTimer() {
    _stopVoltageTimer();
    _voltageTimer = Timer.periodic(_voltageInterval, (_) async {
      final uid = _selectedRemoteUID;
      if (uid != null && isConnected) {
        await _gs.voltageReq(uid);
      }
    });
  }

  void _stopVoltageTimer() {
    _voltageTimer?.cancel();
    _voltageTimer = null;
  }

  Future<void> requestVoltage(String uid) async {
    if (isConnected) {
      await _gs.voltageReq(uid);
    }
  }

  // ---------------------------------------------------------------------------
  // Settings / misc
  // ---------------------------------------------------------------------------

  Future<bool> uploadSettings() => _settings.uploadToDevice();

  void applyChannelPreset(ChannelPreset preset) {
    _settings.applyChannelPreset(preset);
    notifyListeners();
  }

  void selectPort(String? port) {
    _selectedPort = port;
    notifyListeners();
  }

  /// 1 Hz notify tick — the equivalent of the Java desktop app's ui-refresh
  /// scheduler: guarantees packet-age/tile updates even when the device
  /// event cadence stalls.
  void _startUiRefreshTimer() {
    _uiRefreshTimer =
        Timer.periodic(_uiRefreshInterval, (_) => notifyListeners());
  }

  @override
  void dispose() {
    _disposed = true;
    // detach the log listener: in-flight log writes (they chain
    // asynchronously) must not notify the disposed ChangeNotifier
    _log.onNewEntry = null;
    _portScanTimer?.cancel();
    _uiRefreshTimer?.cancel();
    _stopVoltageTimer();
    _gs.dispose();
    super.dispose();
  }
}
