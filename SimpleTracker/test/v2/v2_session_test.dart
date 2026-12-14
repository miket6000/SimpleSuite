
import 'package:flutter_test/flutter_test.dart';
import 'package:gps_tracker/logic/v2/v2_frame_codec.dart';
import 'package:gps_tracker/logic/v2/v2_protocol.dart';
import 'package:gps_tracker/logic/v2/v2_session.dart';

/// §5 session semantics against a scripted transport.
/// Port of the Java V2SessionTest.
final class FakeTransport implements V2SessionTransport {
  final sent = <List<int>>[];
  List<int>? nextBytes;
  void Function(List<int> data)? dataListener;

  @override
  void send(List<int> data) {
    sent.add(data);
    final feed = nextBytes;
    nextBytes = null;
    if (feed != null) {
      dataListener?.call(feed);
    }
  }

  @override
  void onDataReceived(void Function(List<int> data) listener) {
    dataListener = listener;
  }

  /// Push raw bytes without a preceding send (session processes any batch).
  void feed(List<int> data) => dataListener?.call(data);
}

final class FakeDevice {
  static List<int> helloResponse({int seq = 1}) =>
      V2FrameCodec.encode(V2Protocol.typeRspOk, seq,
          [0x02, 0x00, 0x0B, 0x00, 0x68, 0x5E, 0xF8, 0xD0]);
}

void main() {
  test('hello parses caps and uid', () async {
    final t = FakeTransport();
    final s = V2Session(t);
    // HELLO rsp: fw 2.0 caps 0x000B uid d0f85e68
    t.nextBytes = FakeDevice.helloResponse();
    final caps = await s.hello();
    expect(caps, 0x000B);
    expect(s.lastHelloUid, 'd0f85e68');
    expect(s.isOperational, isTrue);
  });

  test('command times out when device is silent', () async {
    final t = FakeTransport();
    final s = V2Session(t);
    t.nextBytes = FakeDevice.helloResponse();
    await s.hello();
    final t0 = DateTime.now();
    final rsp = await s.send(V2Protocol.opRadioRead);
    final dt = DateTime.now().difference(t0).inMilliseconds;
    expect(rsp, isNull);
    expect(dt, greaterThanOrEqualTo(4900), reason: 'budget ~5 s, was $dt ms');
    expect(dt, lessThan(6500), reason: 'budget ~5 s, was $dt ms');
    expect(t.sent.length, greaterThanOrEqualTo(2));
  });

  test('rspErr maps to error code', () async {
    final t = FakeTransport();
    final s = V2Session(t);
    t.nextBytes = FakeDevice.helloResponse();
    await s.hello();
    // RADIO_CONFIG with sf=4 → RSP_ERR BAD_ARG(3)
    t.nextBytes = V2FrameCodec.encode(V2Protocol.typeRspErr, 2, [3]);
    final rsp = await s.send(V2Protocol.opRadioConfig, List.filled(9, 0));
    expect(rsp, isNotNull);
    expect(rsp!.ok, isFalse);
    expect(rsp.errorCode, V2Protocol.errBadArg);
  });

  test('events dispatch with their own counter', () async {
    final t = FakeTransport();
    final s = V2Session(t);
    (int, int)? evt;
    s.onEvent = (seq, id, payload) => evt = (seq, id);
    t.nextBytes = FakeDevice.helloResponse();
    await s.hello();
    // EVT_DISCOVERED with device event SEQ=42 (≠ CMD SEQ)
    t.feed(V2FrameCodec.encode(V2Protocol.typeEvt, 42,
        [0x01, 0xD4, 0xC3, 0xB2, 0xA1, 0xB8]));
    expect(evt, isNotNull);
    expect(evt!.$1, 42);
    expect(evt!.$2, V2Protocol.evtDiscovered);
  });

  test('pending commands fail on markDisconnected', () async {
    final t = FakeTransport();
    final s = V2Session(t);
    t.nextBytes = FakeDevice.helloResponse();
    await s.hello();
    final future = s.send(V2Protocol.opRadioRead);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    s.markDisconnected();
    final rsp = await future;
    expect(rsp, isNotNull);
    expect(rsp!.ok, isFalse);
    expect(rsp.errorCode, V2Protocol.errNotSupported);
  });
}
