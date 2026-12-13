package dev.simpletracker.service;

import dev.simpletracker.model.ChannelPreset;
import dev.simpletracker.model.LoraConfig;
import dev.simpletracker.model.Setting;

import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Collections;

/**
 * Manages device settings: creates fresh instances, loads from the device
 * (§4.13 one-shot table) and uploads modified values (§4.14, applied
 * immediately — volatile in v2, caps bit 2 = 0). Also defines the channel
 * presets and option maps.
 */
public final class SettingsService {

    public static final int BASE_FREQUENCY_HZ = 434_000_000;
    public static final int CHANNEL_SPACING_HZ = 200_000;

    public static final List<ChannelPreset> CHANNEL_PRESETS = generateChannelPresets();

    public static final Map<String, Integer> SPREADING_FACTOR_OPTIONS = Map.ofEntries(
            Map.entry("5", 5), Map.entry("6", 6), Map.entry("7", 7), Map.entry("8", 8),
            Map.entry("9", 9), Map.entry("10", 10), Map.entry("11", 11), Map.entry("12", 12));

    public static final Map<String, Integer> BANDWIDTH_OPTIONS = Map.ofEntries(
            Map.entry("7.8 kHz", 0x00), Map.entry("10.4 kHz", 0x08), Map.entry("15.6 kHz", 0x01),
            Map.entry("20.8 kHz", 0x09), Map.entry("31.25 kHz", 0x02), Map.entry("41.7 kHz", 0x0a),
            Map.entry("62.5 kHz", 0x03), Map.entry("125 kHz", 0x04), Map.entry("250 kHz", 0x05),
            Map.entry("500 kHz", 0x06));

    public static final Map<String, Integer> CODING_RATE_OPTIONS = Map.ofEntries(
            Map.entry("4/5", 1), Map.entry("4/6", 2), Map.entry("4/7", 3), Map.entry("4/8", 4));

    public static final Map<String, Integer> POWER_OPTIONS = Map.ofEntries(
            Map.entry("-9 dBm", -9), Map.entry("-8 dBm", -8), Map.entry("-7 dBm", -7),
            Map.entry("-6 dBm", -6), Map.entry("-5 dBm", -5), Map.entry("-4 dBm", -4),
            Map.entry("-3 dBm", -3), Map.entry("-2 dBm", -2), Map.entry("-1 dBm", -1),
            Map.entry("0 dBm", 0), Map.entry("1 dBm", 1), Map.entry("2 dBm", 2),
            Map.entry("3 dBm", 3), Map.entry("4 dBm", 4), Map.entry("5 dBm", 5),
            Map.entry("6 dBm", 6), Map.entry("7 dBm", 7), Map.entry("8 dBm", 8),
            Map.entry("9 dBm", 9), Map.entry("10 dBm", 10), Map.entry("11 dBm", 11),
            Map.entry("12 dBm", 12), Map.entry("13 dBm", 13), Map.entry("14 dBm", 14),
            Map.entry("15 dBm", 15), Map.entry("16 dBm", 16), Map.entry("17 dBm", 17),
            Map.entry("18 dBm", 18), Map.entry("19 dBm", 19), Map.entry("20 dBm", 20),
            Map.entry("21 dBm", 21), Map.entry("22 dBm", 22));

    public static final Map<String, Integer> MODE_OPTIONS = Map.ofEntries(
            Map.entry("Tracker", 1), Map.entry("Ground Station", 2));

    private final GroundStationService gs;
    private final LoggingService log;
    private final Map<String, Setting> settings = new LinkedHashMap<>();

    public SettingsService(GroundStationService gs, LoggingService log) {
        this.gs = gs;
        this.log = log;
        settings.putAll(createDefaults());
    }

    public Map<String, Setting> settings() {
        return Collections.unmodifiableMap(settings);
    }

    /** Load all settings from the connected device (§4.13: one-shot table). */
    public void loadFromDevice() {
        Map<String, Integer> device = gs.settingsGet();
        if (device == null) {
            log.error("SETTINGS_GET failed");
            return;
        }
        if (device.isEmpty()) {
            log.info("Device settings table empty");
            return;
        }
        for (Map.Entry<String, Setting> entry : settings.entrySet()) {
            Integer value = device.get(entry.getKey());
            if (value != null) {
                entry.getValue().setValue(value);
            }
            // stamp the baseline for every setting (device value if present,
            // else the compiled default) so any user edit is uploaded
            entry.getValue().setInitialValue(entry.getValue().value());
        }
        log.info("Loaded " + device.size() + " settings from device");
    }

    /**
     * Upload all modified settings to the device.
     *
     * @return true if all succeeded, false if any failed.
     */
    /** Upload all modified settings (§4.14; applies immediately, volatile). */
    public boolean uploadToDevice() {
        boolean allOk = true;
        for (Map.Entry<String, Setting> entry : settings.entrySet()) {
            Setting setting = entry.getValue();
            if (setting.modified()) {
                boolean ok = gs.settingsSet(entry.getKey(), setting.value());
                if (ok) {
                    setting.setInitialValue(setting.value());
                    log.info("Setting " + entry.getKey() + " updated to " + setting.value());
                } else {
                    log.error("Device rejected setting " + entry.getKey());
                    allOk = false;
                }
            }
        }
        return allOk;
    }

    /** Apply a channel preset to the local settings model. */
    public void applyChannelPreset(ChannelPreset preset) {
        Setting f = settings.get("f");
        Setting s = settings.get("s");
        Setting b = settings.get("b");
        Setting c = settings.get("c");
        if (f != null) f.setValue((int) preset.config().frequencyHz());
        if (s != null) s.setValue(preset.config().spreadingFactor());
        if (b != null) b.setValue(preset.config().bandwidth());
        if (c != null) c.setValue(preset.codingRate());
    }

    private static Map<String, Setting> createDefaults() {
        Map<String, Setting> m = new LinkedHashMap<>();
        m.put("f", new Setting("f", "Frequency", 434_000_000, null, null, true,
                "The center frequency in Hz."));
        m.put("s", new Setting("s", "Spread Factor", 9, null, SPREADING_FACTOR_OPTIONS, true,
                "Length of chirp. Affects range and transmission time."));
        m.put("b", new Setting("b", "Bandwidth", 4, null, BANDWIDTH_OPTIONS, true,
                "Lower bandwidth increases range but reduces speed."));
        m.put("c", new Setting("c", "Coding Rate", 1, null, CODING_RATE_OPTIONS, true,
                "Ratio of data bits to transmitted bits."));
        m.put("d", new Setting("d", "Transmit Power", 22, null, POWER_OPTIONS, true,
                "Transmit power in dBm."));
        m.put("o", new Setting("o", "Over-current", 150, null, null, true,
                "Over-current protection limit in mA."));
        m.put("p", new Setting("p", "Preamble Length", 8, null, null, true,
                "Symbols used for synchronization."));
        m.put("m", new Setting("m", "Mode", 2, null, MODE_OPTIONS, true,
                "1 = Tracker, 2 = Ground Station."));
        return m;
    }

    private static List<ChannelPreset> generateChannelPresets() {
        List<ChannelPreset> presets = new ArrayList<>(25);
        for (int i = 0; i < 25; i++) {
            long freq = BASE_FREQUENCY_HZ + (long) CHANNEL_SPACING_HZ * i;
            String name = "CH" + i + " (" + String.format(Locale.ROOT, "%.3f", freq / 1_000_000.0) + " MHz)";
            presets.add(new ChannelPreset(i, name, new LoraConfig(freq, 10, 3), 1));
        }
        return Collections.unmodifiableList(presets);
    }
}