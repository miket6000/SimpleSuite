package dev.simpletracker.model;

/**
 * Top-level operational state of the application. The provider holds exactly
 * one of these values at any time; each implies what polling/commands are
 * active and what the UI should show.
 */
public enum TrackerState {
    /** No USB connection to the ground station. */
    DISCONNECTED,
    /** Opening the serial port and querying the ground station UID. */
    CONNECTING,
    /** Connected to the ground station, not scanning or paired. */
    IDLE,
    /** SCAN sent, polling D for discovery results. */
    SCANNING,
    /** PAIR command sent, awaiting TACK from the remote tracker. */
    PAIRING,
    /** Paired and receiving tracking data (polling R + L). */
    TRACKING;

    /** Human-readable label for the status bar. */
    public String displayName() {
        return switch (this) {
            case DISCONNECTED -> "Disconnected";
            case CONNECTING -> "Connecting\u2026";
            case IDLE -> "Connected \u2013 Idle";
            case SCANNING -> "Scanning\u2026";
            case PAIRING -> "Pairing\u2026";
            case TRACKING -> "Tracking";
        };
    }
}