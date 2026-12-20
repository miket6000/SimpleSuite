import 'dart:async';
import 'dart:collection';
import 'dart:io' show File;
import 'dart:ui' show Color;

import 'package:flutter/foundation.dart';

import '../logic/telemetry_tracker.dart';
import '../logic/v2/v2_events.dart';
import '../logic/v2/v2_protocol.dart';
import '../models/app_state.dart';
import '../models/lora_config.dart';
import '../models/setting.dart';
import '../models/telemetry_model.dart';
import '../models/tracker_colors.dart';
import '../services/flight_log_service.dart';
import '../services/ground_station_service.dart';
import '../services/logging_service.dart';
import '../services/serial_transport.dart';
import '../services/settings_service.dart';
import 'listen_target_store.dart';
import 'tracker_registry.dart';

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
  // Pair status is device-driven (spec §5.4: EVT_PAIR_STATUS ≤ 8 s
  // pre-v2.1; ≤ 24 × 2500 ms + 8 s = 68 s under CAP_CHANNEL_AUDIT where
  // the pre-pair sweep runs first). The provider no longer trusts the
  // flow to close itself: a §5.4-budget watchdog (see pairBudget) gives
  // up and unsubscribes the row; the first EVT_TELEMETRY for the
  // selected uid still confirms the pair early.
  static const _zeroUid = '00000000';

  // Services
  final LoggingService _log;
  late final GroundStationService _gs;
  late final FlightLogService _flight;
  late final V2SettingsService _settings;
  final TelemetryTracker _tracker = TelemetryTracker();
  final ListenTargetStore _listenTarget = ListenTargetStore();
  final TrackerRegistry _trackerRegistry;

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
  Timer? _pairWatchdog;
  bool _connectInProgress = false;
  bool _discoverActive = false;
  bool _disposed = false;

  // v2.1 listen-only tracking (CR-2): passive subscription to a tracker
  // paired to ANOTHER ground station. The radio is tuned to its channel
  // via RADIO_CONFIG — which REWRITES the device settings table (§4.3
  // v1-'C' logic) — so [_listenOnlyRestore] snapshots the settings the
  // user had, and detaching restores the discovery channel.
  String? _listenOnlyUid;
  int? _listenOnlyChannel;
  ({int f, int s, int b, int c, int d})? _listenOnlyRestore;

  /// §5.4 host pair budget: EVT_PAIR_STATUS ≤ 8 s pre-v2.1; with
  /// CAP_CHANNEL_AUDIT the pre-pair sweep can visit all 24 channels at
  /// its firmware-fixed 2500 ms dwell before the ≤ 8 s handshake. A BUSY
  /// channel additionally runs the uid hunt for up to one TX period +
  /// margin (V2_AUDIT_HUNT_EXTRA_MS = 2200 — spec §5.4/Appendix F put the
  /// worst case at ≈ 24 × 4.7 + 8 ≈ 120 s), so the budget is
  /// 24 × (2500 + 2200) + 8000 + 2000 = 122800 ms (2 s margin). Giving up
  /// earlier would unsubscribe while the firmware sweep is still running
  /// — and the pair would then complete unseen (the lost-pair dead end).
  /// Without cap 4
  /// the v2.0 behaviour (pair against the current settings) keeps the
  /// 8 s budget.
  static const int _pairBudgetCap4Ms = 24 * (2500 + 2200) + 8000 + 2000;
  static const int _pairBudgetMs = 8000;

  // §9.1 preset params for a listen-only tune (the same grid the
  // firmware's audit sweeps and pairs on).
  static const int _listenOnlyPresetSf = 10;
  static const int _listenOnlyPresetBw = 4; // 125 kHz (§9 enum, CR-2.1)

  Duration get pairBudget => Duration(
      milliseconds: capsHas(V2Protocol.capChannelAudit)
          ? _pairBudgetCap4Ms
          : _pairBudgetMs);

  /// Test seam: overrides the pair watchdog budget (null in production).
  @visibleForTesting
  Duration? pairBudgetOverride;

  TrackerProvider(
      {SerialTransport? transport, TrackerRegistry? trackerRegistry})
      : _log = LoggingService(),
        _trackerRegistry = trackerRegistry ?? TrackerRegistry() {
    _flight = FlightLogService(_log);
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
      try {
        // Pairs the flight CSV with the text log's filename stamp; a
        // failure here must not take the provider down either.
        await _flight.init(sessionStamp: _log.sessionStamp);
      } catch (e) {
        debugPrint('Flight log init failed: $e');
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

  /// True while a scan is active (discover window and/or channel-audit
  /// cycle). Driven by the user's intent so Stop Scan clears it
  /// immediately even if an in-flight audit is still draining on the
  /// device (the audit cannot be cancelled; its done-event won't re-arm).
  bool get isScanning => _discoverActive;

  /// CR-4: the unified "listening" notion — the settled state, or the
  /// transient connecting that a tap-to-listen owns (pair watchdog armed:
  /// the invisible AUTO_PAIR handshake / audit sweep is in flight).
  /// Start-Scan gating and the row UI read this, never raw states.
  bool get isListening =>
      _state == TrackerState.listening ||
      (_state == TrackerState.connecting && _pairWatchdog != null);
  bool get isRemoteOnline => _tracker.isRemoteOnline && isConnected;

  String? get groundStationUid => _gs.groundStationUid;
  int get caps => _caps;
  bool capsHas(int bit) => (_caps & bit) != 0;

  String? get selectedPort => _selectedPort;
  List<String> get availablePorts => List.unmodifiable(_availablePorts);

  /// v2.1 listen-only (CR-2): non-null while passively subscribed to a
  /// tracker paired elsewhere ([_listenOnlyUid]); the row's channel is
  /// [_listenOnlyChannel].
  bool get isListenOnly => _listenOnlyUid != null;
  String? get listenOnlyUid => _listenOnlyUid;
  int? get listenOnlyChannel => _listenOnlyChannel;

  /// Devices found by the current/last discovery window (insertion order).
  Map<String, DiscoveredDevice> get discoveredDevices =>
      Map.unmodifiable(_discoveredDevices);
  String? get selectedRemoteUID => _selectedRemoteUID;

  /// The durable registry of every tracker seen (uid, name, channel,
  /// last seen, last position) — owned here, listened to directly by the
  /// widgets that render it (the map's last-known markers and fallback
  /// view).
  TrackerRegistry get registry => _trackerRegistry;

  /// The user-assigned name for [uid], or null when it has no name.
  String? trackerNameFor(String? uid) => _trackerRegistry.nameFor(uid);

  /// What the UI shows for a tracker: its assigned name, else its uid.
  /// Null only when there is no tracker to label.
  String? displayNameFor(String? uid) {
    if (uid == null || uid.isEmpty) return null;
    return _trackerRegistry.nameFor(uid) ?? uid;
  }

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

  /// The paired CSV flight log (every fix + every RSSI observation).
  String? get flightLogPath => _flight.currentLogPath;
  Map<String, Setting> get settings => _settings.settings;

  // ---------------------------------------------------------------------------
  // Device events (Java 6.3 renders)
  // ---------------------------------------------------------------------------

  void _handleEvent(DeviceEvent event) {
    if (_disposed) return;
    // One malformed event must not kill the state task.
    try {
      // Flight capture runs BEFORE the render's selection filtering so
      // the CSV records every tracker heard, not just the selected one.
      _flight.captureEvent(event.event, groundStationUid: _gs.groundStationUid);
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
      unawaited(_log.info('Discovered ${render.uid} (RSSI ${render.rssi})'));
    } else if (render is DiscoveryDoneEvent) {
      if (_discoverActive) {
        // Continuous scan: the DISCOVER window is finite on the device.
        // With CAP_CHANNEL_AUDIT the cycle ALTERNATES: INQ window (finds
        // unpaired trackers on the discovery channel) → CHANNEL_AUDIT
        // (sweeps CH1..24 and finds PAIRED trackers — theirs is the
        // original channel-scan behaviour) → INQ → …
        unawaited(
            _log.info('Discovery window closed: ${render.count} device(s)'));
        if (capsHas(V2Protocol.capChannelAudit) && !_auditInFlight) {
          unawaited(_runAuditSweep());
        } else {
          unawaited(_continueScan());
        }
      } else {
        unawaited(_log.info('Discovery done: ${render.count} device(s)'));
      }
    } else if (render is ChannelHitEvent) {
      _handleChannelHit(render);
    } else if (render is ChannelAuditDoneEvent) {
      // The audit sweep closed (ours when the scan interleaves one in,
      // §7.5/§4.18 — or a foreign/host-driven one): restore cadence.
      _auditInFlight = false;
      if (_pairRecoveryActive) {
        // The recovery sweep ended without hearing the pair target — the
        // tracker is unpaired on the discovery channel, off-air, or on
        // hardware that answers INQ anyway. Give up cleanly.
        unawaited(_log.warning('Lost-pair recovery: $_pairRecoveryUid not '
            'heard on any preset channel'));
        _pairRecoveryActive = false;
        _pairRecoveryUid = null;
      }
      unawaited(_log.info('Channel audit done: first free CH${render.freeCh}'));
      if (_discoverActive) {
        unawaited(_continueScan());
      }
    } else if (render is PairStatusEvent) {
      _handlePairStatus(render.uid, render.statusCode);
    } else if (render is TelemetryEvent) {
      // only the selected (or in-flight pair target) uid renders
      // into the single telemetry slot; a stray device-side row
      // must not flip tiles or "confirm" an unrelated pair
      if (render.uid == _selectedRemoteUID) {
        _tracker.updateRemote(render.fix, render.rssi, render.uid);
        // Registry: every packet is a sighting; a fix with a real
        // position also refreshes the last known location (CR-3: the
        // position rides every compact frame, ~1 Hz).
        _trackerRegistry.observeFix(render.uid, render.fix);
        if (_state == TrackerState.connecting && _pairWatchdog != null) {
          // CR-4: first telemetry confirms the (invisible) pair even
          // without EVT_PAIR_STATUS -> the app is listening
          _transition(TrackerState.listening);
          _persistListenTarget();
        }
      }
    } else if (render is LocalFixEvent) {
      // EVT_LOCAL_FIX decodes to a bare GpsFix (wrapped for typing) —
      // it is the ground station's own position: register it under the
      // HELLO uid so the GS keeps a last-known place on the map too.
      final gsUid = _gs.groundStationUid;
      if (gsUid != null) {
        _trackerRegistry.observeFix(gsUid, render.fix, isGroundStation: true);
      }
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
      unawaited(_log.info('LoRa RX from ${render.uid} (${render.len} B)'));
    } else if (render is OverflowEvent) {
      unawaited(_log.warning('Event queue overflow: ${render.dropped} '
          'dropped (last seq ${render.lastEvtSeq}) - resyncing'));
      _tracker.markOffline();
    }
  }

  void _startPairWatchdog(String uid) {
    _cancelPairWatchdog();
    final budget = pairBudgetOverride ?? pairBudget;
    _pairWatchdog = Timer(budget, () {
      if (_disposed || _state != TrackerState.connecting) return;
      // §5.4 budget expired without EVT_PAIR_STATUS (or confirming
      // telemetry): give up, and drop the row the SUBSCRIBE created
      // (§4.8 — it stays unpaired otherwise).
      unawaited(_log.warning('Pair status for $uid not received within '
          '${budget.inMilliseconds} ms (§5.4 budget) — giving up'));
      _transition(TrackerState.idle);
      unawaited(_gs.unsubscribe(uid));
      // No PAIR_STATUS at all — the pair may still have completed (e.g. a
      // lost ACKED event). Sweep for the tracker before giving up on it.
      unawaited(_recoverLostPair(uid));
    });
  }

  void _cancelPairWatchdog() {
    _pairWatchdog?.cancel();
    _pairWatchdog = null;
  }

  /// EVT_CHANNEL_HIT (v2.1 §6.1). The audit hit IS the channel truth —
  /// the label is built straight from the channel number, never from the
  /// settings derivation (that stays the old-firmware fallback, §4.8).
  ///
  /// Foreign-pair model (CR-2, listen-only): a hit for a uid that is NOT
  /// our in-flight pair target belongs to another ground station (the
  /// sweep heard it on a busy channel). It is recorded with its channel
  /// and [DiscoveredDevice.pairedElsewhere] = true. Per the user
  /// decision, such a row IS trackable — as a strictly passive listen
  /// (RADIO_CONFIG to its channel + SUBSCRIBE flags=0, no AUTO_PAIR, no
  /// VOLTAGE_REQ; see [_attachListenOnly]). A hit FOR our pair target
  /// (state == PAIRING, uid == selected) is the §6.1 case-(b) chosen-
  /// channel announcement and marks [isPaired].
  void _handleChannelHit(ChannelHitEvent e) {
    if (e.uid == _zeroUid) {
      // §6.1: threshold-only hit — a channel is busy but no frame
      // decoded, so there is no device identity to record.
      unawaited(_log.info(
          'Channel hit CH${e.ch} (no uid, RSSI ${e.rssi}) — channel busy'));
      return;
    }
    // The registry records every uid heard on a channel — including
    // trackers paired to another ground station — so they stay listable
    // and mappable after the sweep ends.
    _trackerRegistry.observeSeen(e.uid, channel: e.ch);
    final isOurPair = (e.uid == _selectedRemoteUID && isListening) ||
        (_pairRecoveryActive && e.uid == _pairRecoveryUid);
    final next = Map<String, DiscoveredDevice>.of(_discoveredDevices);
    final existing = next[e.uid];
    if (existing != null) {
      existing.rssi = e.rssi;
      existing.channelName = 'CH${e.ch}';
      // latest truth wins: a device seen paired elsewhere is no longer
      // ours, and vice versa
      existing.isPaired = isOurPair;
      existing.pairedElsewhere = !isOurPair;
    } else {
      // A foreign tracker heard during the sweep may never have been
      // DISCOVERED (paired trackers never answer) — create the row.
      next[e.uid] = DiscoveredDevice(
        uid: e.uid,
        rssi: e.rssi,
        channelName: 'CH${e.ch}',
        isPaired: isOurPair,
        pairedElsewhere: !isOurPair,
      );
      _discoveredDevices = next;
    }
    unawaited(_log.info('Channel hit CH${e.ch} ${e.uid} (RSSI ${e.rssi})'
        '${isOurPair ? " — chosen for our pair" : " — paired elsewhere"}'));
    if (_pairRecoveryActive && e.uid == _pairRecoveryUid) {
      // The lost pair is alive on CHn — attach listen-only now. The
      // attach's RADIO_CONFIG preempts the rest of the sweep device-side
      // (CR-4 abort restores the pre-sweep config), so no AUDIT_DONE will
      // fire for it and _completePairRecovery clears _auditInFlight.
      unawaited(_completePairRecovery(next[e.uid]!));
    }
  }

  void _handlePairStatus(String uid, int statusCode) {
    final status = PairStatus.tryFrom(statusCode);
    if (status == null) {
      // §6 preamble: unknown status values degrade conservatively — a
      // failed pair, never a throw.
      unawaited(_log.warning(
          'Pair status $statusCode unknown for $uid — treating as failed'));
      if (_state == TrackerState.connecting) {
        _transition(TrackerState.idle);
      }
      return;
    }
    switch (status) {
      case PairStatus.acked:
        unawaited(_log.info('Pair ACKED for $uid'));
        _selectedRemoteUID = uid;
        final d = _discoveredDevices[uid];
        if (d != null) {
          d.isPaired = true;
          if (!capsHas(V2Protocol.capChannelAudit)) {
            // CR-1 fallback (old firmware): no channel event exists, so
            // the label is derived from the GS settings as of the pair —
            // it must not drift when the user later changes them.
            d.channelName =
                V2SettingsService.pairChannelLabel(_settings.settings);
          }
          // cap 4 set: the chosen channel arrived via EVT_CHANNEL_HIT
          // (§6.1 case b) just before this event; if that hit was lost
          // the label stays unknown ('CH—') — no fabricated derivation.
        }
        // The registry's channel came from the audit hit when cap 4
        // delivered it; the old-firmware fallback derives it from the
        // pair label here. A parse failure (off-grid label) records no
        // channel rather than an invented one.
        _trackerRegistry.observeSeen(uid,
            channel: d != null ? _presetChannelOf(d) : null);
        _reservedChannels[_nextChannelIndex % 24] = uid;
        _nextChannelIndex++;
        _transition(TrackerState.listening);
        _persistListenTarget();
      case PairStatus.timeout:
        unawaited(_log.warning('Pair timed out for $uid'));
        if (_state == TrackerState.connecting) {
          _transition(TrackerState.idle);
        }
        // The tracker may still have paired (lost PAIR_ACK): sweep the
        // grid for its telemetry and attach listen-only when heard.
        unawaited(_recoverLostPair(uid));
      case PairStatus.rejected:
        unawaited(_log.warning('Pair rejected for $uid'));
        if (_state == TrackerState.connecting) {
          _transition(TrackerState.idle);
        }
      case PairStatus.noChannel:
        // §4.8: every preset channel is busy — the pair FAILS, no
        // PAIR_CMD was sent, and the row created at RSP_OK stays
        // unpaired; the host unsubscribes it (fire-and-forget).
        unawaited(_log
            .warning('Pair NO_CHANNEL for $uid — all preset channels busy'));
        if (_state == TrackerState.connecting) {
          _transition(TrackerState.idle);
        }
        unawaited(_gs.unsubscribe(uid));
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
      // CR-4: cold-start restore — re-attach to the persisted listening
      // target (the focus-loss fix: One UI kills the app in the
      // background; the tracker keeps transmitting on its channel).
      await _restoreListenTarget();
    } catch (e) {
      unawaited(_log.error('Connect error: $e'));
      _transition(TrackerState.disconnected);
    } finally {
      _connectInProgress = false;
    }
  }

  Future<void> disconnect() async {
    _connectInProgress = false;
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
    _discoverActive = false;
    // A disconnect kills the port: a pending sweep can never report DONE,
    // so its in-flight bookkeeping must not survive into the next session.
    _auditInFlight = false;
    _pairRecoveryActive = false;
    _pairRecoveryUid = null;
    _tracker.resetRemoteTracking();
    _transition(TrackerState.disconnected);
  }

  void _transition(TrackerState newState) {
    if (_disposed || _state == newState) return;
    unawaited(_log.state(_state.name, newState.name));
    // leaving the listen-flow transient closes the §5.4 pair-status watch
    if (newState != TrackerState.connecting) {
      _cancelPairWatchdog();
    }
    _state = newState;
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // Discovery
  // ---------------------------------------------------------------------------

  void clearDiscoveredDevices() {
    // Detach an active listen/pair selection (unsubscribes + restores
    // radio). If a scan is active, stop it too so the cleared list does
    // not immediately repopulate and the UI doesn't stay "scanning".
    final needsDetach = _selectedRemoteUID != null ||
        _state == TrackerState.listening ||
        _state == TrackerState.connecting;
    final needsScanStop = _discoverActive || _state == TrackerState.scanning;
    if (needsScanStop) {
      // Drop scan intent immediately so the UI/races see a stopped scan
      // even before the device-side cancel completes.
      _discoverActive = false;
    }
    if (needsDetach || needsScanStop) {
      unawaited(() async {
        if (needsScanStop) {
          await stopScan(); // cancels the device-side window
        }
        if (needsDetach) {
          await _stopListeningSession();
        }
        if (_disposed) return;
        _discoveredDevices = {};
        notifyListeners();
      }());
    } else {
      _discoveredDevices = {};
      notifyListeners();
    }
  }

  /// CR-3 follow-up: after Clear Devices (or any detach) the radio must
  /// be back on the discovery channel (the pair left it on the preset
  /// channel) or the next scan broadcasts where no unpaired tracker
  /// listens. Restores from the settings table (f/s/b — the discovery
  /// channel definition, §4.8).
  Future<void> _restoreDiscoveryRadio() async {
    if (!isConnected) return;
    final s = _settings.settings;
    if (!await _gs.radioConfig(s['f']!.value, s['s']!.value, s['b']!.value,
        s['c']!.value, s['d']!.value)) {
      await _log.error('RADIO_CONFIG restore rejected (Clear Devices)');
    } else {
      await _log.serial('> RADIO_CONFIG restored the discovery channel');
    }
  }

  void _mergeDevice(String uid, int rssi) {
    _trackerRegistry.observeSeen(uid);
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
    if (_discoverActive || !isConnected || _disposed) return;
    // Mark intent immediately so the UI shows "Stop Scan" and so a
    // concurrent startScan() can't double-enter while we wait.
    _discoverActive = true;
    // CR-4: an in-flight CHANNEL_AUDIT sweep owns the radio (it cannot be
    // cancelled from the host). Wait for it to end — it restores the
    // discovery channel on EVT_CHANNEL_AUDIT_DONE — before broadcasting
    // DISCOVER onto whatever channel the sweep happens to be tuning.
    // Bounded: a missing/stuck audit-done must not wedge Start Scan.
    // The bound must cover a FULL sweep: 24 × 1 s dwell + up to 2.2 s uid
    // hunt per busy channel (≈ 40+ s with ambient ISM hits).
    final auditWaitDeadline = DateTime.now().add(const Duration(seconds: 50));
    while (_auditInFlight && isConnected && !_disposed && _discoverActive) {
      if (DateTime.now().isAfter(auditWaitDeadline)) {
        await _log.warning('CHANNEL_AUDIT still in flight; proceeding');
        _auditInFlight = false;
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    if (!isConnected || _disposed || !_discoverActive) {
      _discoverActive = false;
      if (_state == TrackerState.scanning) _transition(TrackerState.idle);
      return;
    }
    // DISCOVER broadcasts on the discovery channel — leave a passive
    // listen first if one is active (the foreign row goes stale cleanly).
    await _detachListenOnly();
    // The radio may ALSO have been left on a foreign channel by a
    // PREVIOUS session: a force-stop while listen-tuned leaves the
    // device-side radio wherever it was, and a cold-started app has no
    // session knowledge of that tune. Every INQ would then broadcast
    // into a channel where no unpaired tracker listens (paired trackers
    // are still found — the audit sweep tunes per channel — so the
    // symptom is silently missing INQ-only responders). Re-tune to the
    // discovery channel unconditionally before the first INQ.
    await _restoreDiscoveryRadio();
    _discoveredDevices = {};
    _transition(TrackerState.scanning);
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
    // Do not clear _auditInFlight: the device-side sweep cannot be
    // cancelled and startScan() must wait for it to finish before
    // touching the radio. The audit-done handler clears it (and won't
    // re-arm because _discoverActive is now false).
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
      if (!_discoverActive && _state == TrackerState.scanning) {
        _transition(TrackerState.idle);
      }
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
      if (_state == TrackerState.scanning) {
        _transition(TrackerState.idle);
      }
    }
  }

  bool _auditInFlight = false;

  /// Lost-pair recovery (the PAIR_ACK-dead-end fix): after a pair TIMEOUT
  /// the tracker may still have completed the handshake — it commits on
  /// PAIR_CMD receipt while the ground station commits on the ACK, so a
  /// lost ACK leaves it paired on its chosen preset channel, transmitting
  /// there every fix and deaf to discovery (paired trackers never answer
  /// INQ). The recovery sweeps the preset grid hunting that telemetry; a
  /// hit for the pair target attaches listen-only. One attempt per failed
  /// pair — a miss leaves the row for the normal flows.
  bool _pairRecoveryActive = false;
  String? _pairRecoveryUid;

  /// One CHANNEL_AUDIT sweep inside the continuous scan (cap 4): the
  /// firmware sweeps CH1..24 and streams EVT_CHANNEL_HIT for every
  /// tracker heard (paired ones included — this is how the scan finds
  /// trackers sitting on their preset channels), then
  /// EVT_CHANNEL_AUDIT_DONE re-arms the DISCOVER window via the render
  /// path. The sweep cannot be cancelled once started (no cancel
  /// opcode): Stop Scan takes effect when the sweep ends.
  ///
  /// dwell=1000 is the §4.18 default and is NOT a tuning nicety: tracker
  /// telemetry bursts are GPS-locked to UTC whole seconds (1 Hz, ~0.5 s
  /// airtime), so the 500 ms window has a blind band — a visit arriving
  /// MID-BURST reads hot-hot samples (no energy contrast), opens RX after
  /// the preamble (un-decodable) and starts CAD after the burst ends, so
  /// the channel reads FREE despite a full-strength transmitter. At
  /// 1000 ms the window always contains a burst onset (measured: 500 ms
  /// caught 2/4 sweeps with back-to-back misses, 1000 ms caught 3/3).
  Future<void> _runAuditSweep() async {
    if (!_discoverActive || !isConnected || _disposed || _auditInFlight) {
      return;
    }
    _auditInFlight = true;
    await Future<void>.delayed(Duration.zero);
    if (!_discoverActive || !isConnected || _disposed) {
      _auditInFlight = false;
      return;
    }
    await _log.serial('> CHANNEL_AUDIT dwell=1000 (paired-tracker sweep)');
    if (!await _gs.channelAudit(dwellMs: 1000)) {
      _auditInFlight = false;
      await _log.error('CHANNEL_AUDIT rejected');
      if (_discoverActive) {
        unawaited(_continueScan()); // keep the cycle alive (INQ only)
      }
    }
  }

  /// Lost-pair recovery sweep (see the field docs above). Standalone
  /// CHANNEL_AUDIT at the §4.18 default dwell; the EVT_CHANNEL_HIT for
  /// the pair target completes it via [_completePairRecovery],
  /// EVT_CHANNEL_AUDIT_DONE without one gives up (handled in the render
  /// path). Rejected (RADIO_BUSY — e.g. a pre-pair sweep still running
  /// past the watchdog budget) simply cancels the attempt.
  Future<void> _recoverLostPair(String uid) async {
    if (_disposed || !isConnected || _auditInFlight) return;
    // v2.1-only: the recovery hunts the §9.1 preset grid; old firmware
    // has no CHANNEL_AUDIT (the attempt would be NOT_SUPPORTED noise).
    if (!capsHas(V2Protocol.capChannelAudit)) return;
    _pairRecoveryActive = true;
    _pairRecoveryUid = uid;
    _auditInFlight = true;
    await Future<void>.delayed(Duration.zero);
    if (_disposed || !isConnected || !_pairRecoveryActive) {
      _auditInFlight = false;
      return;
    }
    unawaited(_log
        .serial('> CHANNEL_AUDIT dwell=1000 (lost-pair recovery for $uid)'));
    if (!await _gs.channelAudit(dwellMs: 1000)) {
      _auditInFlight = false;
      _pairRecoveryActive = false;
      _pairRecoveryUid = null;
      await _log.error('CHANNEL_AUDIT rejected (lost-pair recovery)');
    }
  }

  /// The recovery sweep heard the lost pair's own uid on its channel: the
  /// handshake DID complete on the air. Attach listen-only (tune +
  /// SUBSCRIBE flags=0 — no second pair attempt; the tracker is paired
  /// and no longer listens on the discovery channel).
  Future<void> _completePairRecovery(DiscoveredDevice device) async {
    final uid = _pairRecoveryUid;
    _auditInFlight = false;
    _pairRecoveryActive = false;
    _pairRecoveryUid = null;
    unawaited(_log.info('Lost pair recovered: $uid is alive on '
        '${device.channelName} — attaching listen-only'));
    _selectedRemoteUID = device.uid;
    await _attachListenOnly(device);
    if (_state == TrackerState.listening) {
      _persistListenTarget();
    }
  }

  // ---------------------------------------------------------------------------
  // Subscribe / pair
  // ---------------------------------------------------------------------------

  // ---------------------------------------------------------------------------
  // CR-4 listening-target persistence (the focus-loss fix)
  // ---------------------------------------------------------------------------

  /// Persist the listening target as soon as the app is listening (an
  /// attach or a completed pair). A cold start re-attaches from this.
  void _persistListenTarget() {
    final uid = _selectedRemoteUID;
    if (uid == null) return;
    final device = _discoveredDevices[uid];
    final ch = device != null ? _presetChannelOf(device) : null;
    unawaited(_listenTarget.save(uid, ch ?? _listenOnlyChannel));
  }

  void _clearListenTarget() {
    unawaited(_listenTarget.clear());
  }

  /// Cold-start restore (the focus-loss fix, bench-verified defect): the
  /// app was killed by the OS in the background; the TRACKER is still
  /// paired and transmitting on its channel while the fresh provider has
  /// no rows and no channel knowledge — the UI showed "no tracker"
  /// forever (a paired tracker never answers discovery). With the
  /// persisted target: synthesize the row, tune (channel known) +
  /// SUBSCRIBE flags=0, telemetry resumes.
  Future<void> _restoreListenTarget() async {
    if (!isConnected || _selectedRemoteUID != null) return;
    final target = await _listenTarget.load();
    if (target == null) return;
    final uid = target.uid;
    // synthesize the row so the UI shows the tracker we re-attach to
    if (!_discoveredDevices.containsKey(uid)) {
      _mergeDevice(uid, 0);
      if (target.channel != null) {
        _discoveredDevices[uid]!.channelName = 'CH${target.channel}';
      }
      notifyListeners();
    }
    await _log.info('Restoring listening target $uid'
        '${target.channel != null ? " on CH${target.channel}" : ""}');
    await selectRemoteUID(uid);
  }

  /// CR-4: stop listening (shared by the row's Stop button and Clear
  /// Devices): unsubscribe the device-side row, restore the radio to the
  /// discovery channel (the listen snapshot, or the settings table for a
  /// pair-path listen) and drop the tracking state.
  Future<void> _stopListeningSession() async {
    // Stop any active scan: Clear Devices / deselect must not leave a
    // scan running that blocks the next Start Scan.
    _discoverActive = false;
    final previous = _selectedRemoteUID;
    if (previous != null && isConnected) {
      // unsubscribe the device-side row BEFORE dropping the local
      // reference (a null-row unsubscribe must not wedge the state task)
      await _gs.unsubscribe(previous);
    }
    await _detachListenOnly();
    if (_listenOnlyRestore == null) {
      await _restoreDiscoveryRadio();
    }
    _selectedRemoteUID = null;
    _cancelPairWatchdog();
    _pairRecoveryActive = false;
    _pairRecoveryUid = null;
    _tracker.resetRemoteTracking();
    _clearListenTarget();
    if (_state == TrackerState.listening ||
        _state == TrackerState.connecting ||
        _state == TrackerState.scanning) {
      _transition(TrackerState.idle);
    }
  }

  Future<void> selectRemoteUID(String? uid) async {
    if (uid != null && !_discoveredDevices.containsKey(uid)) {
      return;
    }
    final device = uid != null ? _discoveredDevices[uid] : null;
    if (uid == null && isConnected) {
      await _stopListeningSession();
      notifyListeners();
      return;
    }
    _selectedRemoteUID = uid;
    notifyListeners();

    if (uid != null && isConnected) {
      // A user tap cancels any pending lost-pair recovery — the user chose
      // a different target.
      _pairRecoveryActive = false;
      _pairRecoveryUid = null;
      // Both tap flows start with a radio-mutating command (RADIO_CONFIG
      // for a known channel, SUBSCRIBE for a pair) — CR-4 makes those
      // ABORT an in-flight sweep device-side, so no AUDIT_DONE will ever
      // fire for it and the in-flight bookkeeping must be dropped here.
      _auditInFlight = false;
      if (_discoverActive) {
        // Selecting a tracker ends the scan: cancel the device-side
        // window first so the continuous rescan cannot fire a fresh
        // DISCOVER behind the pairing exchange on the same radio.
        _discoverActive = false;
        if (await _gs.discoverCancel()) {
          await _log.serial('> DISCOVER_CANCEL');
        }
      }
      // Note: an in-flight CHANNEL_AUDIT sweep cannot be cancelled and may
      // still own the radio until EVT_CHANNEL_AUDIT_DONE. We don't block
      // here (tests drive delivery via pumpUntil; a real audit finishes on
      // its own and the done-handler won't re-arm because _discoverActive
      // is now false).
      // CR-4 unified model: channel KNOWN (audit hit, or our own pair
      // from this session) -> tune + subscribe flags=0, no pair
      // handshake; channel UNKNOWN -> the AUTO_PAIR handshake runs
      // invisibly while connecting (first telemetry -> listening).
      if (device != null && device.channelName != null) {
        await _attachListenOnly(device);
      } else {
        // leave the foreign channel first (the radio must be on the
        // discovery channel for the sweep + PAIR_CMD)
        await _detachListenOnly();
        _transition(TrackerState.connecting);
        // §5.4: arm the pair-status budget (8 s, or ~120 s under
        // CAP_CHANNEL_AUDIT where the pre-pair sweep + hunt can run).
        _startPairWatchdog(uid);
        // SUBSCRIBE AUTO_PAIR: the firmware pairs (air round trip
        // ≤ 8 s after the v2.1 sweep) and streams EVT_PAIR_STATUS;
        // telemetry confirms. The UI shows only "Connecting…".
        if (!await _gs.subscribe(uid, 0x01)) {
          await _log.error('SUBSCRIBE rejected for $uid');
          _transition(TrackerState.idle);
        }
        await _log.serial('> SUBSCRIBE $uid AUTO_PAIR (listening…)');
      }
    } else if (uid == null && isConnected) {
      await _detachListenOnly();
      _tracker.resetRemoteTracking();
      _transition(TrackerState.idle);
    }
    notifyListeners();
  }

  /// CR-4 attach: the channel is KNOWN (audit hit, or our own pair from
  /// this session) — RADIO_CONFIG to its §9.1 preset channel, then
  /// SUBSCRIBE flags=0 (row created, NO pairing attempted — §4.8).
  /// Receive-only: no AUTO_PAIR is ever re-sent for this uid and
  /// VOLTAGE_REQ is suppressed (vbat rides TELEMETRY_COMPACT since CR-3).
  Future<void> _attachListenOnly(DiscoveredDevice device) async {
    final ch = _presetChannelOf(device);
    if (ch == null) {
      // a foreign hit always carries its channel; this is belt-and-braces
      await _log.error('No channel known for ${device.uid} — cannot listen');
      _transition(TrackerState.idle);
      return;
    }
    final previousListen = _listenOnlyUid;
    if (previousListen != null && previousListen != device.uid) {
      // switching targets: the old passive row is dropped (it goes stale
      // anyway once the radio moves — single-channel hardware)
      unawaited(_gs.unsubscribe(previousListen));
    }
    final s = _settings.settings;
    final freq = V2SettingsService.baseFrequencyHz +
        ch * V2SettingsService.channelSpacingHz;
    // snapshot once: the settings the user had before the passive tune
    // (detaching restores them — §4.3's RADIO_CONFIG rewrote the table)
    _listenOnlyRestore ??= (
      f: s['f']!.value,
      s: s['s']!.value,
      b: s['b']!.value,
      c: s['c']!.value,
      d: s['d']!.value,
    );
    final restore = _listenOnlyRestore!;
    // passive listen: cr/tx power carried through unchanged (they are
    // irrelevant to RX and RADIO_CONFIG would otherwise rewrite them)
    if (!await _gs.radioConfig(
        freq, _listenOnlyPresetSf, _listenOnlyPresetBw, restore.c, restore.d)) {
      await _log.error('RADIO_CONFIG rejected for CH$ch');
      _listenOnlyRestore = null;
      _transition(TrackerState.idle);
      return;
    }
    if (!await _gs.subscribe(device.uid, 0x00)) {
      await _log.error('SUBSCRIBE rejected for ${device.uid}');
      _listenOnlyRestore = null;
      _transition(TrackerState.idle);
      return;
    }
    _listenOnlyUid = device.uid;
    _listenOnlyChannel = ch;
    _tracker.resetRemoteTracking(); // fresh telemetry slot for this tracker
    _transition(TrackerState.listening);
    unawaited(_log.info('Listening to ${device.uid} on CH$ch'));
  }

  /// Leave the listen-only subscription: restore the settings/radio the
  /// user had before the passive tune (the foreign row stays subscribed
  /// device-side and goes stale once the radio moves — single-channel
  /// hardware; EVT_OFFLINE closes it cleanly).
  Future<void> _detachListenOnly() async {
    final restore = _listenOnlyRestore;
    _listenOnlyUid = null;
    _listenOnlyChannel = null;
    _listenOnlyRestore = null;
    if (restore == null || !isConnected) return;
    if (!await _gs.radioConfig(
        restore.f, restore.s, restore.b, restore.c, restore.d)) {
      await _log.error('RADIO_CONFIG restore rejected');
      return;
    }
    await _log.serial('> RADIO_CONFIG restored the discovery channel');
  }

  /// 'CH7' → 7; 'CH—'/'434.55 MHz' → null (a foreign hit always stores
  /// the `CH<n>` form, so this only fails on a lost hit).
  static int? _presetChannelOf(DiscoveredDevice device) {
    final name = device.channelName;
    if (name == null) return null;
    final m = RegExp(r'^CH(\d+)$').firstMatch(name);
    return m == null ? null : int.parse(m.group(1)!);
  }

  // (The voltage-request path was REMOVED in CR-3: battery voltage rides
  // every TELEMETRY_COMPACT frame on air and arrives as EVT_VOLTAGE —
  // ~1 Hz instead of the old 30 s poll; no request traffic exists.)

  // ---------------------------------------------------------------------------
  // Tracker names (app-local labels; the uid is never changed)
  // ---------------------------------------------------------------------------

  /// Name or rename a tracker — a pass-through to the registry. An empty
  /// [name] clears the label so the row/marker falls back to the uid.
  /// The provider also notifies: consumers that only rebuild on provider
  /// ticks must not depend on the 1 Hz refresh timer for a rename.
  Future<void> setTrackerName(String uid, String name) async {
    _trackerRegistry.setName(uid, name);
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // Tracker colours (app-local; the uid is never changed)
  // ---------------------------------------------------------------------------

  /// The stored colour id for [uid] (a [TrackerColors] palette id), or
  /// null when the tracker has none.
  String? trackerColorIdFor(String? uid) => _trackerRegistry.colorFor(uid);

  /// The resolved colour for [uid], or null when the tracker has no
  /// colour (or its stored id is no longer in the palette) — rendering
  /// then falls back to the defaults.
  Color? trackerColorFor(String? uid) =>
      TrackerColors.byId(trackerColorIdFor(uid));

  /// Assign a colour to a tracker — a pass-through to the registry.
  /// Null clears it. The provider also notifies: consumers that only
  /// rebuild on provider ticks must not depend on the 1 Hz refresh
  /// timer for a colour change.
  Future<void> setTrackerColor(String uid, String? colorId) async {
    _trackerRegistry.setColor(uid, colorId);
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // Misc
  // ---------------------------------------------------------------------------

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
    _cancelPairWatchdog();
    _gs.dispose();
    _trackerRegistry.dispose();
    super.dispose();
  }
}
