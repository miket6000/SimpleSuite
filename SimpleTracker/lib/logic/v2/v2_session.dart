import 'dart:async';
import 'dart:convert';

import 'v2_frame_codec.dart';
import 'v2_protocol.dart';

/// Terminal response to a command.
class V2Rsp {
  final int seq;
  final bool ok;
  final int errorCode;
  final List<int> payload;

  V2Rsp(this.seq, this.ok, this.errorCode, this.payload);

  factory V2Rsp.ok(int seq, List<int> payload) =>
      V2Rsp(seq, true, 0, payload);

  factory V2Rsp.err(int seq, int code) =>
      V2Rsp(seq, false, code, const []);
}

/// Connection states (§5.4).
enum V2SessionState { disconnected, connecting, operational }

/// Byte transport feeding the session (raw frames; see SerialTransport).
abstract interface class V2SessionTransport {
  void send(List<int> data);
  void onDataReceived(void Function(List<int> data) listener);
}

/// Async device events (§6.1).
typedef V2EventListener = void Function(
    int eventSeq, int eventId, List<int> payload);

/// DBG frames (§4.17) — optional, never relied upon.
typedef V2DebugListener = void Function(String line);

/// V2 session over a byte transport (spec §5): SEQ allocation, one-in-flight
/// command futures keyed on SEQ, 5 000 ms response timeout, EVT dispatch
/// (device event counter — never matched against CMD SEQ), HELLO gating and
/// reconnect handling.
///
/// Port of SimpleTrackerJava `core/.../logic/v2/V2Session.java`. Java blocks
/// the caller on a monitor until the response; the Dart port returns a Future
/// that completes with the terminal response (or null on timeout/session
/// down). The re-entrancy contract carries over: never call [send] from an
/// event/debug/state callback — the response is delivered by the same byte
/// handler; re-entering from it can deadlock or reorder (TrackerProvider
/// marshals events onto its own queue for exactly this reason).
class V2Session {
  static const _responseBudgetMs = Duration(milliseconds: 5000);

  final V2SessionTransport transport;
  final _codec = V2FrameCodec();
  final _pending = <int, Completer<V2Rsp?>>{};
  int _seqCounter = 0;

  V2SessionState _state = V2SessionState.disconnected;
  String? _helloUid;

  void Function(V2SessionState s) onState = (_) {};
  V2EventListener onEvent = (_, __, ___) {};
  V2DebugListener onDebug = (_) {};
  void Function() onMalformed = () {};

  V2Session(this.transport) {
    transport.onDataReceived(_onBytes);
  }

  V2SessionState get state => _state;

  bool get isOperational => _state == V2SessionState.operational;

  /// Ground-station UID from the last HELLO, or null.
  String? get lastHelloUid => _helloUid;

  void _setState(V2SessionState s) {
    _state = s;
    onState(s);
  }

  void _onBytes(List<int> data) {
    final dropsBefore = _codec.drops;
    // Feed the accumulated buffer; the decoder keeps partial-frame state
    // between calls, so appending is enough (Java kept an rxBuffer only to
    // coalesce executor batches — Dart delivers synchronously).
    final frames = _codec.feed(data);
    // fire on the delta only — the counter is cumulative, so a >0 check
    // would spam every future batch after the first drop
    if (_codec.drops > dropsBefore) {
      onMalformed();
    }
    for (final f in frames) {
      _handle(f);
    }
  }

  void _handle(V2Frame f) {
    switch (f.type) {
      case V2Protocol.typeRspOk:
        _complete(f.seq, V2Rsp.ok(f.seq, f.payload));
      case V2Protocol.typeRspErr:
        final code = f.payload.isNotEmpty ? f.payload[0] & 0xFF : 0;
        _complete(f.seq, V2Rsp.err(f.seq, code));
      case V2Protocol.typeEvt:
        if (f.payload.isNotEmpty) {
          onEvent(f.seq, f.payload[0] & 0xFF, f.payload.sublist(1));
        }
      case V2Protocol.typeDbg:
        onDebug(utf8.decode(f.payload, allowMalformed: true));
      default:
        // spec: device never receives other types
        break;
    }
  }

  void _complete(int seq, V2Rsp rsp) {
    final c = _pending.remove(seq);
    if (c == null) return;
    if (!c.isCompleted) c.complete(rsp);
  }

  /// Queue one command; completes with the terminal response or null on
  /// timeout / transport throw / session down.
  Future<V2Rsp?> send(int opcode, [List<int>? payload]) async {
    if (_state == V2SessionState.disconnected) return null;
    final seq = (++_seqCounter) & 0xFFFF;
    // CMD payload = [opcode u8][args...] (spec §4)
    final body = <int>[opcode, ...(payload ?? const <int>[])].toList();
    final frame = V2FrameCodec.encode(V2Protocol.typeCmd, seq, body);
    final c = Completer<V2Rsp?>();
    _pending[seq] = c;
    try {
      transport.send(frame);
    } catch (_) {
      _pending.remove(seq);
      return null;
    }
    final timer = Timer(_responseBudgetMs, () {
      final leftover = _pending.remove(seq);
      if (leftover != null && !leftover.isCompleted) leftover.complete(null);
    });
    final rsp = await c.future;
    timer.cancel();
    return rsp;
  }

  /// HELLO (§4.1). Returns the caps word, or -1 on failure. The uid is
  /// captured from the HELLO payload ([fw2][caps u16][uid u32]).
  Future<int> hello() async {
    _setState(V2SessionState.connecting);
    final rsp = await send(V2Protocol.opHello, const []);
    if (rsp == null || !rsp.ok || rsp.payload.length < 8) {
      _setState(V2SessionState.disconnected);
      return -1;
    }
    final caps = (rsp.payload[2] & 0xFF) | ((rsp.payload[3] & 0xFF) << 8);
    final uid = (rsp.payload[4] & 0xFF) |
        ((rsp.payload[5] & 0xFF) << 8) |
        ((rsp.payload[6] & 0xFF) << 16) |
        ((rsp.payload[7] & 0xFF) << 24);
    _helloUid = uid.toRadixString(16).padLeft(8, '0');
    _setState(V2SessionState.operational);
    return caps;
  }

  void markDisconnected() {
    if (_state != V2SessionState.disconnected) {
      _setState(V2SessionState.disconnected);
      _helloUid = null;
      // fail any pending commands so their waiters unblock
      for (final seq in _pending.keys.toList()) {
        _complete(seq, V2Rsp.err(seq, V2Protocol.errNotSupported));
      }
      _pending.clear();
    }
  }

  void dispose() {
    // No executor to shut down in Dart; pending waiters are failed so
    // callers unblock (mirrors Java executor.shutdownNow semantics).
    markDisconnected();
  }
}
