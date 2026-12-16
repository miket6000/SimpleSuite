/// Immutable LoRa radio configuration used for pairing and channel switching.
/// V2 (Java reference parity): gained codingRate + txPower; the v2.1 grid
/// (CR-2.1) and the discovery default both run BW125 (enum 4).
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

  /// V2 discovery default: 434 MHz, SF9, BW125 (enum 4) — the firmware's
  /// discovery-channel settings defaults (spec §8; §9.1 forbids pairing
  /// onto this channel in v2.1).
  static const v2Discovery = LoraConfig(
    frequencyHz: 434000000,
    spreadingFactor: 9,
    bandwidth: 4,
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
/// [pairedElsewhere] marks a tracker seen ONLY as a v2.1 channel-audit
/// hit (EVT_CHANNEL_HIT): it is paired to a DIFFERENT ground station. It
/// never answers discovery while paired, so it is not pairable by us —
/// the row records its channel but the Track button stays off until it
/// reboots (which unpairs it and returns it to the discovery channel).
class DiscoveredDevice {
  final String uid;
  int rssi;
  final LoraConfig? trackingConfig;

  /// Channel label derived at pair ACK from the ground station's current
  /// settings (the firmware pairs against the CURRENT GS settings —
  /// v2proto.c V2_OP_SUBSCRIBE AUTO_PAIR): 'CHn' on the preset grid,
  /// '434.55 MHz' off-grid; null while the device is still
  /// discovery-owned (EVT_DISCOVERED carries no channel data) or the
  /// frequency is unknown.
  /// v2.1 (caps bit 4): the real channel arrives via EVT_CHANNEL_HIT
  /// instead — busy hits for foreign trackers, and the chosen channel
  /// immediately before EVT_PAIR_STATUS ACKED for our own pairs; the
  /// settings derivation is then only the old-firmware fallback.
  String? channelName;
  bool isPaired;

  /// True when the device is known to be paired to another ground
  /// station (audit hit with a non-zero uid that is not our pair).
  bool pairedElsewhere;

  DiscoveredDevice({
    required this.uid,
    required this.rssi,
    this.trackingConfig,
    this.channelName,
    this.isPaired = false,
    this.pairedElsewhere = false,
  });

  /// Sidebar-row channel label: the paired channel, or the 'CH—'
  /// placeholder while no channel has been assigned.
  String get channelLabel => channelName ?? 'CH—';

  @override
  String toString() => 'DiscoveredDevice($uid, rssi=$rssi, '
      'paired=$isPaired, elsewhere=$pairedElsewhere, ch=$channelName)';
}
