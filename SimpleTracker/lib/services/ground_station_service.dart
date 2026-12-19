import 'dart:async';

import 'logging_service.dart';
import 'serial_transport.dart';
import '../logic/v2/v2_events.dart';
import '../logic/v2/v2_protocol.dart';
import '../logic/v2/v2_session.dart';

/// Decoded event wrapper delivered to [GroundStationService.setEventListener].
class DeviceEvent {
  final int seq;
  final int eventId;
  final V2Event? event;
  const DeviceEvent(this.seq, this.eventId, this.event);
}

/// High-level, typed async API for a SimpleTracker ground station running
/// the V2 binary protocol (spec §4–§6). Owns the V2Session, exposes one
/// async method per spec opcode, and delivers device events through a
/// decoded callback.
///
/// Port of SimpleTrackerJava `core/.../service/GroundStationService.java`,
/// scoped per the approved plan (D4) to the ops the app actually drives:
/// HELLO, INFO, DISCOVER/DISCOVER_CANCEL, SUBSCRIBE/UNSUBSCRIBE,
/// SUBS_READ, VOLTAGE_REQ, SETTINGS_GET, SETTINGS_SET. The Java methods
/// nothing calls (radioConfig/radioRead, pairDirect, reboot, debugMode,
/// SEND_AIR, SETTINGS_SAVE/RELOAD, FACTORY) are deliberately not ported.
class GroundStationService {
  final SerialTransport transport;
  final LoggingService log;
  final V2Session session;

  String? _groundStationUid;
  int _caps = 0;
  void Function()? _onDisconnected;
  void Function(DeviceEvent e) _eventConsumer = (_) {};

  GroundStationService(this.transport, this.log)
      : session = V2Session(V2SessionTransportAdapter(transport, log)) {
    session.onState = (s) {
      if (s == V2SessionState.disconnected) {
        _groundStationUid = null;
        _onDisconnected?.call();
      }
    };
    session.onEvent = (seq, eventId, payload) {
      final decoded = parseV2Event(eventId, payload);
      unawaited(log.serial('< EVT ${eventId.toRadixString(16)}'
          '${decoded != null ? ' $decoded' : ''}'));
      _eventConsumer(DeviceEvent(seq, eventId, decoded));
    };
    session.onDebug = (line) {
      unawaited(log.serial('< DBG $line'));
    };
    session.onMalformed = () {
      unawaited(log.error('Malformed frame dropped (resynced)'));
    };
  }

  /// Decoded device events (delivered synchronously on the byte-handler
  /// path — do not call ops re-entrantly from here).
  void setEventListener(void Function(DeviceEvent e) listener) {
    _eventConsumer = listener;
  }

  void setOnDisconnected(void Function() onDisconnected) {
    _onDisconnected = onDisconnected;
  }

  bool isConnected() => session.isOperational && transport.isOpen;

  String? get groundStationUid => _groundStationUid;

  int get caps => _caps;

  bool capsHas(int bit) => (_caps & bit) != 0;

  // Connection lifecycle -------------------------------------------------------

  Future<List<String>> listPorts() => transport.listPorts();

  Future<SerialDeviceInfo?> getDeviceInfo(String portName) async {
    try {
      return await transport.getDeviceInfo(portName);
    } catch (_) {
      return null;
    }
  }

  Future<List<SerialDeviceInfo>> getSimpleTrackerDevices() async {
    try {
      return await transport.getSimpleTrackerDevices();
    } catch (_) {
      return const [];
    }
  }

  /// Open [portName], run the §5.4 connect sequence (HELLO → caps →
  /// INFO → SUBS_READ) and report the ground-station UID.
  ///
  /// Returns the UID string on success (OPERATIONAL), null on failure.
  Future<String?> connect(String portName) async {
    try {
      if (!await transport.openPort(portName, 115200)) {
        await log.error('Open failed: $portName');
        return null;
      }
      await log.serial('> open $portName');
      await transport.flushInputBuffer();

      _caps = await session.hello();
      if (!session.isOperational) {
        await log.error('HELLO failed (not a v2 device?)');
        await transport.closePort();
        return null;
      }
      await log.serial('> HELLO caps=0x${_caps.toRadixString(16)
          .toUpperCase().padLeft(4, '0')}');
      // HELLO payload: [fw_major][fw_minor][caps u16][uid u32] — the
      // ground-station UID comes from HELLO (INFO carries no UID).
      _groundStationUid = session.lastHelloUid;
      if (_groundStationUid == null) {
        await log.error('HELLO carried no UID');
        return null;
      }

      final info = await sendOp(V2Protocol.opInfo);
      if (info == null) {
        // do not leak an open port / OPERATIONAL session: the
        // provider would show DISCONNECTED while the port stays open
        await log.error('INFO after HELLO failed');
        session.markDisconnected();
        await transport.closePort();
        return null;
      }
      final subs = await sendOp(V2Protocol.opSubsRead);
      await log.serial('> SUBS_READ rows='
          '${(subs != null && subs.payload.isNotEmpty) ? subs.payload[0] & 0xFF : '?'}');
      if (subs == null) {
        await log.error('SUBS_READ after HELLO failed');
        session.markDisconnected();
        await transport.closePort();
        return null;
      }
      return _groundStationUid;
    } catch (e) {
      // any unexpected throw mid-sequence must not leak an open port
      // in OPERATIONAL state (the provider would show DISCONNECTED)
      await log.error('Connect failed: $e');
      session.markDisconnected();
      try {
        await transport.closePort();
      } catch (_) {}
      return null;
    }
  }

  Future<void> disconnect() async {
    _groundStationUid = null;
    session.markDisconnected();
    try {
      await transport.closePort();
    } catch (_) {}
    await log.info('Disconnected');
  }

  Future<void> dispose() async {
    session.dispose();
    try {
      await transport.dispose();
    } catch (_) {}
  }

  // Operation surface (§4) -------------------------------------------------------

  /// Send the HELLO-gated op and surface RSP_ERR as a log line.
  Future<V2Rsp?> sendOp(int opcode, [List<int>? payload]) async {
    if (!session.isOperational) {
      await log
          .error('Op ${opcode.toRadixString(16)} while not OPERATIONAL');
      return null;
    }
    final rsp = await session.send(opcode, payload);
    if (rsp != null && !rsp.ok) {
      await log.error(
          'Op ${opcode.toRadixString(16)} -> RSP_ERR ${rsp.errorCode}');
    }
    return rsp;
  }

  /// INFO (§4.2): [freq u32][sf][bw][cr][txpwr][mode][vbat u16][uptime u32][fw 0].
  Future<List<int>?> info() async {
    final rsp = await sendOp(V2Protocol.opInfo);
    final p = rsp?.payload;
    if (rsp == null || !rsp.ok || p == null || p.length < 16) return null;
    return [
      _u32(p, 0), // freq
      p[4] & 0xFF, // sf
      p[5] & 0xFF, // bw
      p[6] & 0xFF, // coding rate
      _signed8(p[7]), // tx power
      p[8] & 0xFF, // mode
      (p[9] & 0xFF) | ((p[10] & 0xFF) << 8), // vbat mv
      _u32(p, 11), // uptime s
    ];
  }

  /// DISCOVER (§4.5): stream EVT_DISCOVERED/DISCOVERY_DONE until the window.
  Future<bool> discover([int windowMs = 6000, int maxDevices = 10]) async {
    final payload = [windowMs & 0xFF, (windowMs >> 8) & 0xFF, maxDevices];
    final rsp = await sendOp(V2Protocol.opDiscover, payload);
    return rsp != null && rsp.ok;
  }

  /// DISCOVER_CANCEL (§4.6).
  Future<bool> discoverCancel() async {
    final rsp = await sendOp(V2Protocol.opDiscoverCancel);
    return rsp != null && rsp.ok;
  }

  /// CHANNEL_AUDIT (§4.18, v2.1; requires caps bit 4): the firmware
  /// sweeps CH1..CH24 itself (matched-modem listen per channel) and
  /// streams EVT_CHANNEL_HIT for every BUSY channel heard, then
  /// EVT_CHANNEL_AUDIT_DONE with the first free channel. Async — RSP_OK
  /// immediately, the sweep runs for ≈ 24 × dwell + hunts (up to ~120 s
  /// worst case). The radio is off the discovery channel for the
  /// duration; the device restores the pre-sweep config at the end.
  /// Args optional-carry by LEN (§4.5): 1 B = defaults, 4 B = dwell+stop.
  Future<bool> channelAudit({int dwellMs = 500, bool stopOnFree = false}) async {
    final payload = <int>[
      dwellMs & 0xFF,
      (dwellMs >> 8) & 0xFF,   // dwell_ms u16 LE (clamped 10..5000, §4.18)
      stopOnFree ? 1 : 0,
    ];
    final rsp = await sendOp(V2Protocol.opChannelAudit, payload);
    return rsp != null && rsp.ok;
  }

  /// RADIO_CONFIG (§4.3): `[freq u32][sf u8][bw u8][cr u8][tx_pwr u8]`.
  /// `RSP_OK` once the radio re-entered receive on the new parameters.
  /// ⚠ The device applies the v1 'C' logic: this REWRITES the settings
  /// table ('f','s','b','c','d'). The v2.1 listen-only flow uses it to
  /// passively tune to a foreign pair's channel and must snapshot the
  /// prior settings to restore the discovery channel on detach.
  /// Valid ranges (§4.3): sf 5–12, bw 0–6, cr 1–4, pwr −9…22.
  Future<bool> radioConfig(
      int freqHz, int sf, int bw, int codingRate, int txPowerDbm) async {
    final payload = <int>[
      ..._le32(freqHz),
      sf & 0xFF,
      bw & 0xFF,
      codingRate & 0xFF,
      txPowerDbm & 0xFF, // int8 on the wire (−9 → 0xF7)
    ];
    final rsp = await sendOp(V2Protocol.opRadioConfig, payload);
    return rsp != null && rsp.ok;
  }

  /// SUBSCRIBE (§4.8): flags bit 0 = AUTO_PAIR, bit 1 = LOCAL_FIX_STREAM.
  Future<bool> subscribe(String uid, int flags) async {
    final payload = List<int>.from(uidBytes(uid));
    payload.add(flags);
    final rsp = await sendOp(V2Protocol.opSubscribe, payload);
    return rsp != null && rsp.ok;
  }

  /// UNSUBSCRIBE (§4.9).
  Future<bool> unsubscribe(String uid) async {
    final rsp = await sendOp(V2Protocol.opUnsubscribe, uidBytes(uid));
    return rsp != null && rsp.ok;
  }

  /// SUBS_READ (§4.10): [n][uid u32][flags u8]×n (uid → flags).
  Future<Map<String, int>> subsRead() async {
    final out = <String, int>{};
    final rsp = await sendOp(V2Protocol.opSubsRead);
    final p = rsp?.payload;
    if (rsp == null || !rsp.ok || p == null || p.isEmpty) return out;
    final n = p[0] & 0xFF;
    for (var i = 0; i < n; i++) {
      final off = 1 + i * 5;
      if (off + 5 > p.length) break;
      out[_formatUid(_u32(p, off))] = p[off + 4] & 0xFF;
    }
    return out;
  }

  /// VOLTAGE_REQ (§4.12): an air round trip — the reply may take > 5 s and
  /// arrives via EVT_VOLTAGE.
  Future<bool> voltageReq(String uid) async {
    final rsp = await sendOp(V2Protocol.opVoltageReq, uidBytes(uid));
    return rsp != null && rsp.ok;
  }

  /// SETTINGS_GET (§4.13). Returns null when the command failed
  /// (timeout / error) and an empty map for a valid but empty table.
  Future<Map<String, int>?> settingsGet() async {
    final rsp = await sendOp(V2Protocol.opSettingsGet);
    if (rsp == null || !rsp.ok) return null;
    final p = rsp.payload;
    final n = p.isNotEmpty ? p[0] & 0xFF : 0;
    final out = <String, int>{};
    for (var i = 0; i < n; i++) {
      final off = 1 + i * 5;
      if (off + 5 > p.length) break;
      out[String.fromCharCode(p[off] & 0xFF)] = _u32(p, off + 1);
    }
    return out;
  }

  /// SETTINGS_SET (§4.14): applies radio-able labels immediately.
  Future<bool> settingsSet(String label, int value) async {
    final payload = [label.codeUnitAt(0) & 0xFF, ..._le32(value)];
    final rsp = await sendOp(V2Protocol.opSettingsSet, payload);
    return rsp != null && rsp.ok;
  }

  // Helpers ----------------------------------------------------------------------

  static int _u32(List<int> p, int off) {
    return (p[off] & 0xFF) |
        ((p[off + 1] & 0xFF) << 8) |
        ((p[off + 2] & 0xFF) << 16) |
        ((p[off + 3] & 0xFF) << 24);
  }

  static int _signed8(int v) =>
      (v & 0xFF) >= 0x80 ? (v & 0xFF) - 0x100 : (v & 0xFF);

  static List<int> _le32(int v) =>
      [v & 0xFF, (v >> 8) & 0xFF, (v >> 16) & 0xFF, (v >> 24) & 0xFF];

  static String _formatUid(int v) => v.toRadixString(16).padLeft(8, '0');

  /// Pack a uid hex string into 4 wire bytes, little-endian
  /// ("d0f85e68" ⇒ 68 5E F8 D0), matching the Java reference.
  static List<int> uidBytes(String uidHex) {
    final s = uidHex.replaceAll(RegExp('[^0-9a-fA-F]'), '');
    final out = List<int>.filled(4, 0);
    for (var i = 0; i < 4; i++) {
      out[i] = int.parse(s.substring((3 - i) * 2, (3 - i) * 2 + 2), radix: 16);
    }
    return out;
  }

  /// Wire transport callbacks. Must be called once after construction.
  void wireTransportEvents() {
    transport.onError((t) {
      log.error('Transport error: $t');
    });
    transport.onDone(() => session.markDisconnected());
  }
}

/// Adapts the app SerialTransport to the session's narrow transport view.
/// Also the raw-byte capture point: every TX frame is hex-dumped at the
/// `serial` level (commands are rare — keep them visible), and every RX
/// chunk is hex-dumped file-only (transport bursts must not flood the
/// Serial view) so the text log carries the complete byte stream.
class V2SessionTransportAdapter implements V2SessionTransport {
  final SerialTransport _transport;
  final LoggingService _log;

  V2SessionTransportAdapter(this._transport, this._log);

  @override
  void send(List<int> data) {
    unawaited(_log.serial('> TX ${data.length} B: ${v2HexDump(data)}'));
    _transport.send(data);
  }

  @override
  void onDataReceived(void Function(List<int> data) listener) =>
      _transport.onDataReceived((data) {
        unawaited(
            _log.raw('< RX ${data.length} B: ${v2HexDump(data)}'));
        listener(data);
      });
}

/// Uppercase hex pairs, space-separated (e.g. `A5 5A 02 01 …`).
String v2HexDump(List<int> bytes) => bytes
    .map((b) => (b & 0xFF).toRadixString(16).padLeft(2, '0').toUpperCase())
    .join(' ');
