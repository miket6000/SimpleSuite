import '../../models/gps_fix.dart';
import 'gps_packet_codec.dart';
import 'v2_protocol.dart';

/// Decoded V2 events (spec §6.1). EVT_SEQ is a device event counter, never a
/// CMD SEQ; EVT_OVERFLOW is a resync cue.
///
/// Port of SimpleTrackerJava `core/.../logic/v2/V2Events.java`.
sealed class V2Event {
  const V2Event();
}

final class DiscoveredEvent extends V2Event {
  final String uid;
  final int rssi;
  const DiscoveredEvent(this.uid, this.rssi);

  @override
  String toString() => 'Discovered(uid: $uid, rssi: $rssi)';
}

final class DiscoveryDoneEvent extends V2Event {
  final int count;
  const DiscoveryDoneEvent(this.count);

  @override
  String toString() => 'DiscoveryDone(count: $count)';
}

final class PairStatusEvent extends V2Event {
  final String uid;
  final int statusCode;
  final int rssi;
  const PairStatusEvent(this.uid, this.statusCode, this.rssi);

  @override
  String toString() => 'PairStatus(uid: $uid, status: $statusCode, rssi: $rssi)';
}

final class TelemetryEvent extends V2Event {
  final String uid;
  final int rssi;
  final GpsFix fix;
  const TelemetryEvent(this.uid, this.rssi, this.fix);

  @override
  String toString() => 'Telemetry(uid: $uid, rssi: $rssi, fix: $fix)';
}

final class VoltageEvent extends V2Event {
  final String uid;
  final int mv;
  final int rssi;
  const VoltageEvent(this.uid, this.mv, this.rssi);

  @override
  String toString() => 'Voltage(uid: $uid, mv: $mv, rssi: $rssi)';
}

final class LoraRxEvent extends V2Event {
  final String uid;
  final int rssi;
  final int len;
  final List<int> payload;
  const LoraRxEvent(this.uid, this.rssi, this.len, this.payload);

  @override
  String toString() =>
      'LoraRx(uid: $uid, rssi: $rssi, len: $len, ${payload.length} B)';
}

final class OfflineEvent extends V2Event {
  final String uid;
  final int ageSeconds;
  const OfflineEvent(this.uid, this.ageSeconds);

  @override
  String toString() => 'Offline(uid: $uid, age: ${ageSeconds}s)';
}

final class OverflowEvent extends V2Event {
  final int dropped;
  final int lastEvtSeq;
  const OverflowEvent(this.dropped, this.lastEvtSeq);

  @override
  String toString() =>
      'Overflow(dropped: $dropped, lastEvtSeq: $lastEvtSeq)';
}

/// Local-fix events (EVT_LOCAL_FIX) wrap the decoded bare [GpsFix].
final class LocalFixEvent extends V2Event {
  final GpsFix fix;
  const LocalFixEvent(this.fix);

  @override
  String toString() => 'LocalFix($fix)';
}

/// v2.1 EVT_CHANNEL_HIT (§6.1). (a) During a sweep: a BUSY channel —
/// [ch] is the preset channel 1..24, [uid]/[rssi] the strongest heard
/// signal (uid 0 when only the RSSI threshold fired). (b) Immediately
/// before EVT_PAIR_STATUS ACKED: [ch] is the CHOSEN channel of the pair.
final class ChannelHitEvent extends V2Event {
  final int ch;
  final String uid;
  final int rssi;
  const ChannelHitEvent(this.ch, this.uid, this.rssi);

  @override
  String toString() => 'ChannelHit(ch: $ch, uid: $uid, rssi: $rssi)';
}

/// v2.1 EVT_CHANNEL_AUDIT_DONE (§6.1): terminates a standalone
/// CHANNEL_AUDIT sweep (the pre-pair flow is terminated by
/// EVT_PAIR_STATUS instead). [freeCh] = the free channel found
/// (`stop_on_free`: where the sweep stopped; full sweep: the lowest free
/// channel), 0 = none of CH1..24 is free.
final class ChannelAuditDoneEvent extends V2Event {
  final int freeCh;
  const ChannelAuditDoneEvent(this.freeCh);

  @override
  String toString() => 'ChannelAuditDone(freeCh: $freeCh)';
}

String _uid4(List<int> p, int off) =>
    _u32(p, off).toRadixString(16).padLeft(8, '0');

int _u32(List<int> p, int off) {
  return (p[off] & 0xFF) |
      ((p[off + 1] & 0xFF) << 8) |
      ((p[off + 2] & 0xFF) << 16) |
      ((p[off + 3] & 0xFF) << 24);
}

int _u16(List<int> p, int off) =>
    (p[off] & 0xFF) | ((p[off + 1] & 0xFF) << 8);

/// Parse one event body (event-id byte already stripped by the session).
/// Returns null for malformed events (dropped silently, mirrors the device).
V2Event? parseV2Event(int eventId, List<int> p) {
  try {
    switch (eventId) {
      case V2Protocol.evtDiscovered:
        return DiscoveredEvent(_uid4(p, 0), _signed8(p[4]));
      case V2Protocol.evtDiscoveryDone:
        return DiscoveryDoneEvent(p[0] & 0xFF);
      case V2Protocol.evtPairStatus:
        return PairStatusEvent(_uid4(p, 0), p[4] & 0xFF, _signed8(p[5]));
      // spec 6.1: [uid u32][rssi i8][19 B GpsPacket] = 24 B after
      // the ev byte; a wrong length is a device bug, not "no fix"
      case V2Protocol.evtTelemetry:
        if (p.length != 24) return null;
        return TelemetryEvent(
            _uid4(p, 0), _signed8(p[4]), GpsPacketCodec.decode(p, 5));
      case V2Protocol.evtVoltage:
        return VoltageEvent(_uid4(p, 0), _u16(p, 4), _signed8(p[6]));
      case V2Protocol.evtLoraRx:
        // Deviation from the Java reference, documented: Java zero-pads a
        // declared payload length beyond the body; Dart drops the event
        // instead of fabricating zero bytes in an air payload.
        final len = p[5] & 0xFF;
        return LoraRxEvent(_uid4(p, 0), _signed8(p[4]), len,
            p.sublist(6, 6 + len));
      case V2Protocol.evtOffline:
        return OfflineEvent(_uid4(p, 0), _u16(p, 4));
      case V2Protocol.evtOverflow:
        return OverflowEvent(_u16(p, 0), _u16(p, 2));
      // [19 B GpsPacket] after the ev byte; wrong length = drop
      case V2Protocol.evtLocalFix:
        if (p.length != 19) return null;
        return LocalFixEvent(GpsPacketCodec.decode(p, 0));
      // v2.1 §6.1: [ch u8][uid u32][rssi i8] = 6 B after the ev byte
      case V2Protocol.evtChannelHit:
        if (p.length != 6) return null;
        return ChannelHitEvent(p[0] & 0xFF, _uid4(p, 1), _signed8(p[5]));
      // v2.1 §6.1: [free_ch u8] = 1 B after the ev byte
      case V2Protocol.evtChannelAuditDone:
        if (p.length != 1) return null;
        return ChannelAuditDoneEvent(p[0] & 0xFF);
      default:
        return null;
    }
  } catch (_) {
    return null; // malformed event: drop silently (mirrors the device)
  }
}

/// Java `(byte)` cast — reinterpret an int as signed 8-bit.
int _signed8(int v) => (v & 0xFF) >= 0x80 ? (v & 0xFF) - 0x100 : (v & 0xFF);
