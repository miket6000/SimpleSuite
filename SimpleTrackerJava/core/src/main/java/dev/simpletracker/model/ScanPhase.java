package dev.simpletracker.model;

/**
 * Phase of a combined scan. A single scan cycle alternates between a
 * discovery pass (SCAN on the discovery channel) and a full channel sweep
 * (channels 1-24) so that both unpaired trackers and already-paired trackers
 * are found without separate user actions.
 */
public enum ScanPhase {
    /** Listening for trackers on the discovery channel (SCAN/D poll). */
    DISCOVERY,
    /** Sweeping tracking channels 1-24 for already-paired trackers. */
    CHANNEL_SWEEP;
}