/// V2 protocol constants (docs/COMMUNICATION_SPEC_V2.md).
///
/// Port of SimpleTrackerJava `core/.../model/v2/V2Protocol.java`.
abstract final class V2Protocol {
  static const int sync1 = 0xA5;
  static const int sync2 = 0x5A;
  static const int version = 0x02;
  static const int maxPayload = 128;
  static const int headerLen = 8; // sync2 + ver + type + seq2 + len2
  static const int crcLen = 2;
  static const int maxFrame = headerLen + maxPayload + crcLen;

  // frame types (§3.1)
  static const int typeCmd = 0x01;
  static const int typeRspOk = 0x02;
  static const int typeRspErr = 0x03;
  static const int typeEvt = 0x04;
  static const int typeDbg = 0x05;

  // error codes (§3.2)
  static const int errBadLen = 1;
  static const int errBadOpcode = 2;
  static const int errBadArg = 3;
  static const int errBusy = 4;
  static const int errNotSupported = 5;
  static const int errRadioBusy = 6;
  static const int errNoSub = 7;
  static const int errBlocked = 8;

  // opcodes (§4)
  static const int opHello = 0x00;
  static const int opInfo = 0x01;
  static const int opRadioConfig = 0x03;
  static const int opRadioRead = 0x04;
  static const int opDiscover = 0x05;
  static const int opDiscoverCancel = 0x06;
  static const int opPair = 0x07;
  static const int opSubscribe = 0x09;
  static const int opUnsubscribe = 0x0A;
  static const int opSubsRead = 0x0B;
  static const int opSendAir = 0x0C;
  static const int opVoltageReq = 0x0D;
  static const int opSettingsGet = 0x0E;
  static const int opSettingsSet = 0x0F;
  static const int opSettingsSave = 0x10;
  static const int opSettingsReload = 0x11;
  static const int opReboot = 0x12;
  static const int opFactory = 0x13;
  static const int opDebugMode = 0x14;

  // events (§6.1)
  static const int evtDiscovered = 0x01;
  static const int evtDiscoveryDone = 0x02;
  static const int evtPairStatus = 0x03;
  static const int evtTelemetry = 0x04;
  static const int evtVoltage = 0x05;
  static const int evtLoraRx = 0x06;
  static const int evtOffline = 0x07;
  static const int evtOverflow = 0x08;
  static const int evtLocalFix = 0x09;

  // caps bits (§4.1)
  static const int capEvents = 1 << 0;
  static const int capSubscribe = 1 << 1;
  static const int capSettingsPersist = 1 << 2;
  static const int capLocalFixStream = 1 << 3;
}

/// PairStatus codes (§4.7).
enum PairStatus {
  acked(0),
  timeout(1),
  rejected(2);

  final int code;

  const PairStatus(this.code);

  static PairStatus from(int code) {
    for (final s in PairStatus.values) {
      if (s.code == code) return s;
    }
    throw ArgumentError('bad status $code');
  }
}
