import 'dart:async';

import 'package:gps_tracker/logic/v2/v2_frame_codec.dart';
import 'package:gps_tracker/logic/v2/v2_protocol.dart';
import 'package:gps_tracker/services/serial_transport.dart';

/// One scripted command match → response payload (+ optional events).
/// [argsMatch], when given, restricts the script to frames whose args
/// (the bytes after the opcode) start with it — lets one opcode have
/// per-target scripts (e.g. SUBSCRIBE per uid).
final class Scripted {
  final int opcode;
  final List<int> response;
  final List<List<int>> events;
  final List<int>? argsMatch;

  const Scripted(this.opcode, this.response, this.events, {this.argsMatch});
}

/// Scripted V2 device for service/provider tests: answers command frames
/// with canned responses and queues async EVT_* frames that the session
/// must marshal. Unlike the v1 fake, replies are NOT synchronous inside
/// send() — events interleave after the response, matching real device
/// behaviour. (Manual queueFrame payloads wait for pump() so tests control
/// event timing.)
///
/// Port of SimpleTrackerJava `core/src/test/.../state/FakeV2Device.java`.
final class FakeV2Device implements SerialTransport {
  final _scripts = <Scripted>[];
  /// Opcodes the fake never answers (session hits the 5 s budget).
  final _silentOpcodes = <int>{};
  /// Every CMD frame the host sent (opcode byte at [8], args from [9]).
  final sentFrames = <List<int>>[];
  /// HELLO caps word (default v2.1 build, 0x001B — CR-2's
  /// CAP_CHANNEL_AUDIT is advertised; tests wanting v2.0 semantics set 0x0B).
  int caps = 0x1B;
  final _rx = <int>[];
  void Function(List<int> data)? _listener;
  void Function()? _doneListener;
  bool _open = false;
  List<int>? _helloPayload;

  FakeV2Device();

  /// Queue a raw device→host frame; delivered on the next [pump].
  void queueFrame(int type, int seq, List<int> payload) {
    _rx.addAll(V2FrameCodec.encode(type, seq, payload));
  }

  /// Make the fake ignore [opcode] entirely (no response → host timeout).
  void silence(int opcode) => _silentOpcodes.add(opcode);

  /// Script a command: when a CMD with this opcode (and, if given, the
  /// matching args prefix) arrives, reply RSP_OK (empty response unless
  /// scripted). [events] are queued as EVT frames after the RSP frame.
  void onCommand(
          int opcode,
          [List<int> response = const [],
          List<List<int>> events = const [],
          List<int>? argsMatch]) =>
      _scripts.add(Scripted(opcode, response, events, argsMatch: argsMatch));

  /// Deliver everything queued so far to the host listener (one batch).
  void pump() {
    if (_rx.isEmpty) return;
    final batch = List<int>.from(_rx);
    _rx.clear();
    _listener?.call(batch);
  }

  /// The UID the fake HELLO answers with (8 hex chars).
  set uid(String uid) {
    final uidB = List<int>.filled(4, 0);
    for (var i = 0; i < 4; i++) {
      uidB[3 - i] = int.parse(uid.substring(i * 2, i * 2 + 2), radix: 16);
    }
    // HELLO payload: [fw_major][fw_minor][caps u16][uid u32] (fw 2.1)
    _helloPayload = [0x02, 0x01, caps & 0xFF, (caps >> 8) & 0xFF, ...uidB];
  }

  // ---- SerialTransport (byte-raw) -------------------------------------------

  @override
  void send(List<int> data) {
    if (data.length < 10) return;
    final autoDeliver = _listener != null;
    final opcode = data[8] & 0xFF;
    sentFrames.add(List<int>.from(data));
    if (_silentOpcodes.contains(opcode)) return;
    var response = const <int>[];
    var events = const <List<int>>[];
    final args = data.sublist(9); // bytes after the opcode
    for (final s in _scripts) {
      if (s.opcode == opcode &&
          (s.argsMatch == null ||
              args.take(s.argsMatch!.length).toList().toString() ==
                  s.argsMatch.toString())) {
        response = s.response;
        events = s.events;
        break;
      }
    }
    if (opcode == V2Protocol.opHello) {
      response = _helloPayload ?? const []; // scripted HELLO
    }
    // Deliver synchronously (real serial answers in ms, well inside the
    // 5 s budget). Later-queued manual frames still wait for pump().
    if (autoDeliver) {
      _listener?.call(V2FrameCodec.encode(
          V2Protocol.typeRspOk, _seqOf(data), response));
      for (final ev in events) {
        _listener?.call(
            V2FrameCodec.encode(V2Protocol.typeEvt, 1, ev));
      }
    } else {
      _rx.addAll(V2FrameCodec.encode(
          V2Protocol.typeRspOk, _seqOf(data), response));
      for (final ev in events) {
        _rx.addAll(V2FrameCodec.encode(V2Protocol.typeEvt, 1, ev));
      }
    }
  }

  static int _seqOf(List<int> frame) =>
      (frame[4] & 0xFF) | ((frame[5] & 0xFF) << 8);

  @override
  void onDataReceived(void Function(List<int> data) listener) {
    _listener = listener;
  }

  @override
  void onError(void Function(Object error) listener) {}

  @override
  void onDone(void Function() listener) {
    _doneListener = listener;
  }

  /// Simulate the transport disconnect latch (as the real transports do
  /// after an unplug): fire the registered onDone exactly once.
  void fireOnDone() => _doneListener?.call();

  // ---- lifecycle ------------------------------------------------------------

  @override
  Future<List<String>> listPorts() async => const ['/dev/fake0'];

  @override
  Future<SerialDeviceInfo> getDeviceInfo(String portName) async =>
      SerialDeviceInfo(
        portName: '/dev/fake0',
        productName: 'Fake',
        manufacturerName: null,
        vendorId: 0xcafe,
        productId: 0x4000,
        serialNumber: null,
      );

  @override
  Future<List<SerialDeviceInfo>> getSimpleTrackerDevices() async =>
      [await getDeviceInfo('/dev/fake0')];

  @override
  bool get isOpen => _open;

  @override
  Future<void> flushInputBuffer() async => _rx.clear();

  @override
  Future<bool> openPort(String portName, int baudRate) async {
    _open = true;
    return true;
  }

  @override
  Future<void> closePort() async => _open = false;

  @override
  Future<void> dispose() async => _open = false;
}

/// Convenience: drop-in driver for pumping while a test awaits a condition.
Future<void> pumpUntil(
  FakeV2Device fake,
  Future<bool> Function() condition, {
  Duration timeout = const Duration(seconds: 2),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!await condition()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('pumpUntil condition not met');
    }
    fake.pump();
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}
