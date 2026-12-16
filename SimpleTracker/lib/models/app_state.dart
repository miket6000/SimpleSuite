/// Represents the top-level operational state of the application.
///
/// The provider holds exactly one of these values at any time.
/// Each state implies what the UI should show. V2 (Java `TrackerState`
/// parity): DISCOVER-driven SCANNING, SUBSCRIBE AUTO_PAIR-driven PAIRING;
/// steady state is event-streamed telemetry (no polling).
enum TrackerState {
  /// No USB connection to the ground station.
  disconnected,

  /// Opening the serial port and running the §5.4 HELLO sequence.
  connecting,

  /// Connected to the ground station, not scanning or paired.
  idle,

  /// DISCOVER window open; EVT_DISCOVERED streams in.
  scanning,

  /// SUBSCRIBE AUTO_PAIR sent, awaiting EVT_PAIR_STATUS / first telemetry.
  pairing,

  /// Paired and receiving EVT_TELEMETRY / EVT_OFFLINE streams.
  tracking,

  /// v2.1 listen-only (CR-2): subscribed flags=0 to a tracker that is
  /// paired to ANOTHER ground station (EVT_CHANNEL_HIT audit hit). The
  /// radio is passively tuned to its channel — telemetry streams in, but
  /// the subscription is strictly receive-only: no AUTO_PAIR, no
  /// VOLTAGE_REQ, nothing that could interfere with the owning GS.
  listening;

  /// Human-readable label for the status bar (Java parity).
  String get displayName => switch (this) {
        TrackerState.disconnected => 'Disconnected',
        TrackerState.connecting => 'Connecting…',
        TrackerState.idle => 'Connected – Idle',
        TrackerState.scanning => 'Scanning…',
        TrackerState.pairing => 'Pairing…',
        TrackerState.tracking => 'Tracking',
        TrackerState.listening => 'Listening (passive)',
      };
}
