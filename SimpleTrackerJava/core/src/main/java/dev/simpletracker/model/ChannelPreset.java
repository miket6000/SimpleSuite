package dev.simpletracker.model;

/**
 * A named channel preset. Channel 0 is the discovery channel
 * (434.000 MHz); channels 1-24 are spaced 200 kHz apart.
 */
public record ChannelPreset(int number, String name, LoraConfig config, int codingRate) {
}