/// Represents the top-level operational state of the application.
///
/// The provider holds exactly one of these values at any time.
/// CR-4 product model: the app is either **listening to a tracker or
/// not**. Pairing is no longer a user-facing concept — the AUTO_PAIR
/// handshake happens invisibly while *connecting* (as an implementation
/// detail of starting to listen), and the first telemetry flips the app
/// to *listening*.
enum TrackerState {
  /// No USB connection to the ground station.
  disconnected,

  /// Opening the serial port / running the §5.4 HELLO sequence, or the
  /// transient behind a tap-to-listen: the channel-audit sweep, the
  /// (invisible) pair handshake, waiting for the first telemetry.
  connecting,

  /// Connected to the ground station, not listening or scanning.
  idle,

  /// DISCOVER window open; EVT_DISCOVERED streams in.
  scanning,

  /// Subscribed to a tracker (flags=0 tuned to its channel, or paired as
  /// an implementation detail) and receiving EVT_TELEMETRY /
  /// EVT_OFFLINE streams.
  listening;

  /// Human-readable label for the status bar.
  String get displayName => switch (this) {
        TrackerState.disconnected => 'Disconnected',
        TrackerState.connecting => 'Connecting…',
        TrackerState.idle => 'Connected – Idle',
        TrackerState.scanning => 'Scanning…',
        TrackerState.listening => 'Listening',
      };
}
