package dev.simpletracker.service;

import dev.simpletracker.model.ChannelPreset;
import dev.simpletracker.model.Setting;
import dev.simpletracker.state.FakeSerialTransport;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

import java.util.Map;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

/** Settings load/upload/modify semantics against a scripted device. */
class SettingsServiceTest {

    private FakeSerialTransport transport;
    private LoggingService log;
    private GroundStationService gs;
    private SettingsService settings;

    @BeforeEach
    void setUp() {
        transport = new FakeSerialTransport();
        transport.defaultResponses();
        log = new LoggingService();
        gs = new GroundStationService(transport, log);
        gs.wireTransportEvents();
        settings = new SettingsService(gs, log);
    }

    @AfterEach
    void tearDown() {
        gs.dispose();
        log.dispose();
    }

    private void connect() {
        String uid = gs.connect("/dev/ttyACM0");
        assertEquals("A1B2C3D4", uid);
    }

    @Test
    void loadReadsValuesAndMarksInitial() {
        connect();
        transport.responses.put("GET f", "439000000");
        transport.responses.put("GET s", "11");

        settings.loadFromDevice();

        assertEquals(439_000_000, settings.settings().get("f").value());
        assertEquals(11, settings.settings().get("s").value());
        assertEquals(439_000_000, settings.settings().get("f").initialValue());
        assertFalse(settings.settings().get("f").modified());
    }

    @Test
    void uploadOnlySendsModifiedSettings() {
        connect();

        assertEquals(8, settings.settings().size());

        // A fresh upload with no changes must not touch the device.
        transport.sent.clear();
        assertTrue(settings.uploadToDevice());
        assertEquals(0, transport.sent.stream()
                .filter(s -> s.startsWith("SET ")).count());

        // Change spread factor then upload - only that one SET goes out.
        Setting spread = settings.settings().get("s");
        spread.setInitialValue(9);
        spread.setValue(12);
        assertTrue(spread.modified());

        transport.sent.clear();
        assertTrue(settings.uploadToDevice());
        long setCommands = transport.sent.stream().filter(s -> s.startsWith("SET ")).count();
        assertEquals(1, setCommands);
        assertTrue(transport.sent.stream().anyMatch(s -> s.trim().equals("SET s 12")),
                "expected SET s 12 but sent: " + transport.sent);

        assertFalse(spread.modified(), "uploaded setting should no longer be dirty");
    }

    @Test
    void applyChannelPresetMutatesLoRaRowsLocally() {
        // Simulate a loaded device: every setting now has an initial value.
        for (Setting setting : settings.settings().values()) {
            setting.setInitialValue(setting.value());
        }

        ChannelPreset preset = SettingsService.CHANNEL_PRESETS.get(7);
        settings.applyChannelPreset(preset);

        int f = settings.settings().get("f").value();
        int s = settings.settings().get("s").value();
        int b = settings.settings().get("b").value();
        int c = settings.settings().get("c").value();

        assertEquals(preset.config().frequencyHz(), f);
        assertEquals(preset.config().spreadingFactor(), s);
        assertEquals(preset.config().bandwidth(), b);
        assertEquals(preset.codingRate(), c);
        assertTrue(settings.settings().get("s").modified(),
                "preset application should flag changed rows as unsaved");
    }

    @Test
    void settingsAreStableAcrossCalls() {
        Map<String, Setting> first = settings.settings();
        Map<String, Setting> second = settings.settings();
        assertEquals(first.keySet(), second.keySet());
        assertEquals(8, first.size());
    }
}