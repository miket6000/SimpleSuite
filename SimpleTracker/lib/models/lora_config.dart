/// Immutable LoRa radio configuration used for pairing and channel switching.
/// V2 (Java reference parity): gained codingRate + txPower; the discovery
/// default moved to BW62.5 (enum 3).
class LoraConfig {
  final int frequencyHz;
  final int spreadingFactor;
  final int bandwidth;
  final int codingRate;
  final int txPower;

  const LoraConfig({
    required this.frequencyHz,
    required this.spreadingFactor,
    required this.bandwidth,
    this.codingRate = 1,
    this.txPower = 22,
  });

  /// V2 discovery default: 434 MHz, SF9, BW62.5 (enum 3) — the Java
  /// reference `LoraConfig.DISCOVERY`.
  static const v2Discovery = LoraConfig(
    frequencyHz: 434000000,
    spreadingFactor: 9,
    bandwidth: 3,
  );

  @override
  String toString() =>
      'LoraConfig(freq=$frequencyHz, sf=$spreadingFactor, bw=$bandwidth)';
}

/// A remote tracker that has been discovered via the V2 DISCOVER window.
///
/// [isPaired] tracks whether both sides already know the tracking channel:
///   - `false` — found via discovery scan, needs SUBSCRIBE AUTO_PAIR.
///   - `true`  — pair handshake completed (EVT_PAIR_STATUS ACKED).
class DiscoveredDevice {
  final String uid;
  int rssi;
  final LoraConfig? trackingConfig;
  final String? channelName;
  bool isPaired;

  DiscoveredDevice({
    required this.uid,
    required this.rssi,
    this.trackingConfig,
    this.channelName,
    this.isPaired = false,
  });

  @override
  String toString() => 'DiscoveredDevice($uid, rssi=$rssi, '
      'paired=$isPaired, ch=$channelName)';
}
