import 'package:flutter_test/flutter_test.dart';
import 'package:gps_tracker/logic/v2/v2_crc.dart';
import 'package:gps_tracker/logic/v2/v2_frame_codec.dart';
import 'package:gps_tracker/logic/v2/v2_protocol.dart';

/// Wire vectors from spec Appendix A (cross-checked with the firmware's
/// tools/v2bench.py reference codec). Port of the Java V2FrameCodecTest.
List<int> hex(String s) {
  final clean = s.replaceAll(RegExp('[^0-9A-Fa-f]'), '');
  return [
    for (var i = 0; i < clean.length; i += 2)
      int.parse(clean.substring(i, i + 2), radix: 16)
  ];
}

void main() {
  test('appendixA vectors decode byte-exact', () {
    // 1) HELLO cmd SEQ=1
    expect(
      V2FrameCodec.encode(V2Protocol.typeCmd, 1, [0x00]),
      hex('A5 5A 02 01 01 00 01 00 00 EC 49'),
    );
    // 2) HELLO rsp SEQ=1  fw 2.0 caps 0x000B uid 1a2b3c4d (spec-exact)
    expect(
      V2FrameCodec.encode(
          V2Protocol.typeRspOk, 1, hex('02 00 0B 00 4D 3C 2B 1A')),
      hex('A5 5A 02 02 01 00 08 00 02 00 0B 00 4D 3C 2B 1A ED 5E'),
    );
    // 3) INFO cmd SEQ=2
    expect(
      V2FrameCodec.encode(V2Protocol.typeCmd, 2, [0x01]),
      hex('A5 5A 02 01 02 00 01 00 01 1F B7'),
    );
    // 4) DISCOVER cmd SEQ=3 window=6000 max=10
    expect(
      V2FrameCodec.encode(V2Protocol.typeCmd, 3, hex('05 70 17 0A')),
      hex('A5 5A 02 01 03 00 04 00 05 70 17 0A A7 45'),
    );
    // 5) SUBSCRIBE cmd SEQ=4 uid a1b2c3d4 flags=AUTO_PAIR
    expect(
      V2FrameCodec.encode(V2Protocol.typeCmd, 4, hex('09 D4 C3 B2 A1 01')),
      hex('A5 5A 02 01 04 00 06 00 09 D4 C3 B2 A1 01 2B 07'),
    );
    // 6) EVT_DISCOVERED event SEQ=4
    expect(
      V2FrameCodec.encode(V2Protocol.typeEvt, 4, hex('01 D4 C3 B2 A1 B8')),
      hex('A5 5A 02 04 04 00 06 00 01 D4 C3 B2 A1 B8 95 B5'),
    );
    // 7) EVT_TELEMETRY event SEQ=5, zero packet (payload = ev 1 + uid 4
    //    + rssi 1 + 19 B packet = 25; frame = 8 + 25 + 2 = 35)
    final payload7 = List<int>.filled(25, 0);
    payload7[0] = 0x04;
    payload7.setRange(1, 5, hex('D4 C3 B2 A1'));
    payload7[5] = 0xB8;
    final expected7 = List<int>.filled(35, 0);
    expected7[0] = 0xA5;
    expected7[1] = 0x5A;
    expected7[2] = 0x02;
    expected7[3] = 0x04;
    expected7[4] = 0x05;
    expected7[5] = 0x00;
    expected7[6] = 0x19;
    expected7[7] = 0x00;
    expected7.setRange(8, 33, payload7);
    final crc7 = V2Crc.compute(expected7, 2, 31);
    expected7[33] = crc7 & 0xFF;
    expected7[34] = (crc7 >> 8) & 0xFF;
    expect(V2FrameCodec.encode(V2Protocol.typeEvt, 5, payload7), expected7);

    // 8) RSP_ERR SEQ=9 BAD_ARG
    expect(
      V2FrameCodec.encode(V2Protocol.typeRspErr, 9, [0x03]),
      hex('A5 5A 02 03 09 00 01 00 03 E2 F0'),
    );

    // v2.1 device HELLO (Appendix A vector #2b): fw 2.1 caps 0x001B
    expect(
      V2FrameCodec.encode(
          V2Protocol.typeRspOk, 1, hex('02 01 1B 00 4D 3C 2B 1A')),
      hex('A5 5A 02 02 01 00 08 00 02 01 1B 00 4D 3C 2B 1A 08 FC'),
    );

    // 9) CHANNEL_AUDIT cmd SEQ=5 dwell=1000 stop_on_free=1
    expect(
      V2FrameCodec.encode(V2Protocol.typeCmd, 5, hex('15 E8 03 01')),
      hex('A5 5A 02 01 05 00 04 00 15 E8 03 01 8F 71'),
    );

    // 10) EVT_CHANNEL_HIT event SEQ=6  ch=2 busy, uid a1b2c3d4 rssi -72
    expect(
      V2FrameCodec.encode(V2Protocol.typeEvt, 6, hex('0A 02 D4 C3 B2 A1 B8')),
      hex('A5 5A 02 04 06 00 07 00 0A 02 D4 C3 B2 A1 B8 D0 99'),
    );

    // 11) EVT_PAIR_STATUS event SEQ=7  uid a1b2c3d4 NO_CHANNEL rssi -72
    expect(
      V2FrameCodec.encode(
          V2Protocol.typeEvt, 7, hex('03 D4 C3 B2 A1 03 B8')),
      hex('A5 5A 02 04 07 00 07 00 03 D4 C3 B2 A1 03 B8 60 75'),
    );

    // 12) EVT_CHANNEL_AUDIT_DONE event SEQ=8  free_ch=5
    expect(
      V2FrameCodec.encode(V2Protocol.typeEvt, 8, hex('0B 05')),
      hex('A5 5A 02 04 08 00 02 00 0B 05 2B 13'),
    );
  });

  test('decode round-trips all vector types', () {
    final blob = hex('A5 5A 02 01 01 00 01 00 00 EC 49'
        ' A5 5A 02 02 01 00 08 00 02 00 0F 00 4D 3C 2B 1A 4C 58'
        ' A5 5A 02 04 04 00 06 00 01 D4 C3 B2 A1 B8 95 B5'
        ' A5 5A 02 03 09 00 01 00 03 E2 F0');
    final dec = V2FrameCodec();
    final frames = dec.feed(blob);
    expect(frames, hasLength(4));
    expect(frames[0].type, V2Protocol.typeCmd);
    expect(frames[0].seq, 1);
    expect(frames[1].type, V2Protocol.typeRspOk);
    expect(frames[1].payload, hasLength(8));
    expect(frames[2].type, V2Protocol.typeEvt);
    expect(frames[2].payload, hasLength(6));
    expect(frames[3].type, V2Protocol.typeRspErr);
    expect(frames[3].payload, hasLength(1));
    expect(dec.drops, 0);
  });

  test('decode tolerates split feeds', () {
    final blob = hex('A5 5A 02 01 01 00 01 00 00 EC 49');
    final dec = V2FrameCodec();
    var seen = 0;
    for (final b in blob) {
      seen += dec.feed([b]).length;
    }
    expect(seen, 1);
  });

  test('decode drops corrupt CRC and resyncs', () {
    final good = hex('A5 5A 02 01 01 00 01 00 00 EC 49');
    final corrupt = V2FrameCodec.encode(V2Protocol.typeCmd, 2, [0x00]);
    corrupt[corrupt.length - 1] ^= 0x01; // mangle the CRC high byte
    final dec = V2FrameCodec();
    final frames = dec.feed(good);
    frames.addAll(dec.feed(corrupt));
    frames.addAll(dec.feed(good));
    expect(frames, hasLength(2));
    expect(dec.drops, 1);
  });

  test('decode drops oversized LEN', () {
    final bad = hex('A5 5A 02 01 01 00 81 00 00 00 00');
    final dec = V2FrameCodec();
    expect(dec.feed(bad), isEmpty);
    expect(dec.drops, 1);
    // and the next good frame still lands
    expect(
      dec.feed(hex('A5 5A 02 01 01 00 01 00 00 EC 49')),
      hasLength(1),
    );
  });

  test('encode rejects oversized payload', () {
    expect(
      () => V2FrameCodec.encode(V2Protocol.typeCmd, 1, List.filled(129, 0)),
      throwsArgumentError,
    );
  });
}
