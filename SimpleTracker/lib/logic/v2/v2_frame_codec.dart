import 'dart:typed_data';

import 'v2_crc.dart';
import 'v2_protocol.dart';

/// One decoded frame.
final class V2Frame {
  final int type;
  final int seq;
  final List<int> payload;

  V2Frame(this.type, this.seq, List<int> payload)
      : payload = Uint8List.fromList(payload);
}

enum _DecoderState { sync1, sync2, ver, type, seq, len, payload, crc }

/// Streaming V2 frame decoder + encoder (spec §3).
///
/// Frame: A5 5A | 02 | TYPE | SEQ u16le | LEN u16le | payload | CRC16 u16le
/// over VER..payload end. Bad CRC / LEN > 128 frames are dropped silently
/// (the device-side behaviour mirrored here); the decoder resyncs by
/// scanning forward for the sync pattern, so a partial/garbled frame never
/// blocks subsequent frames.
///
/// Port of SimpleTrackerJava `core/.../logic/v2/V2FrameCodec.java`.
class V2FrameCodec {
  _DecoderState _state = _DecoderState.sync1;
  int _type = 0;
  int _seq = 0;
  int _len = 0;
  int _got = 0;
  final List<int> _payload = List.filled(V2Protocol.maxPayload, 0);
  int _crc = 0;
  int _crcLo = 0;
  int _sub = 0;
  int _drops = 0;

  int get drops => _drops;

  /// Feed any number of bytes; returns frames completed by this call.
  List<V2Frame> feed(List<int> data, [int offset = 0, int? count]) {
    final n = count ?? data.length - offset;
    final out = <V2Frame>[];
    for (var i = 0; i < n; i++) {
      final f = _feedByte(data[offset + i]);
      if (f != null) out.add(f);
    }
    return out;
  }

  /// Returns a completed frame, or null.
  V2Frame? _feedByte(int b) {
    switch (_state) {
      case _DecoderState.sync1:
        if (b == V2Protocol.sync1) _state = _DecoderState.sync2;
      case _DecoderState.sync2:
        _state = (b == V2Protocol.sync2) ? _DecoderState.ver : _DecoderState.sync1;
      case _DecoderState.ver:
        if (b == V2Protocol.version) {
          _crc = 0xFFFF;
          _crcByte(b);
          _state = _DecoderState.type;
          _sub = 0;
        } else {
          _state = _DecoderState.sync1;
          return _feedByte(b); // this byte may itself be a sync start
        }
      case _DecoderState.type:
        _type = b & 0xFF;
        _crcByte(b);
        _state = _DecoderState.seq;
        _sub = 0;
      case _DecoderState.seq:
        if (_sub == 0) {
          _seq = b & 0xFF;
        } else {
          _seq |= (b & 0xFF) << 8;
        }
        _crcByte(b);
        if (++_sub == 2) {
          _state = _DecoderState.len;
          _sub = 0;
        }
      case _DecoderState.len:
        // mirror the firmware exactly: CRC covers BOTH len bytes
        if (_sub == 0) {
          _len = b & 0xFF;
        } else {
          _len |= (b & 0xFF) << 8;
        }
        _crcByte(b);
        if (++_sub == 2) {
          if (_len > V2Protocol.maxPayload) {
            _drops++;
            _state = _DecoderState.sync1;
            return null;
          }
          _got = 0;
          _sub = 0; // RX_CRC reuses the sub-counter
          _state = (_len == 0) ? _DecoderState.crc : _DecoderState.payload;
        }
      case _DecoderState.payload:
        _payload[_got++] = b;
        _crcByte(b);
        if (_got == _len) {
          _state = _DecoderState.crc;
          _sub = 0;
        }
      case _DecoderState.crc:
        if (_sub == 0) {
          _crcLo = b & 0xFF;
          _sub = 1;
        } else {
          final want = (_crcLo & 0xFF) | ((b & 0xFF) << 8);
          _state = _DecoderState.sync1;
          if (want == _crc) {
            return V2Frame(_type, _seq, _payload.sublist(0, _len));
          }
          _drops++;
        }
    }
    return null;
  }

  void _crcByte(int b) {
    _crc ^= (b & 0xFF) << 8;
    for (var shift = 0; shift < 2; shift++) {
      _crc = ((_crc << 4) & 0xFFFF) ^ V2Crc.tableNibble((_crc >> 12) & 0x0F);
    }
  }

  /// Build one frame (spec §3).
  static Uint8List encode(int type, int seq, List<int>? payload) {
    final plen = payload?.length ?? 0;
    if (plen > V2Protocol.maxPayload) {
      throw ArgumentError('payload too long');
    }
    final out = Uint8List(V2Protocol.headerLen + plen + V2Protocol.crcLen);
    out[0] = V2Protocol.sync1;
    out[1] = V2Protocol.sync2;
    out[2] = V2Protocol.version;
    out[3] = type;
    out[4] = seq & 0xFF;
    out[5] = (seq >> 8) & 0xFF;
    out[6] = plen & 0xFF;
    out[7] = (plen >> 8) & 0xFF;
    if (plen > 0) out.setRange(8, 8 + plen, payload!);
    final c = V2Crc.compute(out, 2, 6 + plen);
    out[8 + plen] = c & 0xFF;
    out[9 + plen] = (c >> 8) & 0xFF;
    return out;
  }
}
