package dev.simpletracker.logic;

import dev.simpletracker.model.TrackerData;
import dev.simpletracker.model.TrackerData.CommandStatus;
import dev.simpletracker.model.TrackerData.DiscoveryCompleteResponse;
import dev.simpletracker.model.TrackerData.DiscoveryNoneResponse;
import dev.simpletracker.model.TrackerData.DiscoveryWaitResponse;
import dev.simpletracker.model.TrackerData.LocalResponse;
import dev.simpletracker.model.TrackerData.PairAckResponse;
import dev.simpletracker.model.TrackerData.RemoteResponse;
import dev.simpletracker.model.TrackerData.RemoteUIDResponse;
import dev.simpletracker.model.TrackerData.SettingResponse;
import dev.simpletracker.model.TrackerData.UidResponse;
import dev.simpletracker.model.TrackerData.UnknownResponse;
import dev.simpletracker.model.TrackerData.VoltageResponse;
import org.junit.jupiter.api.Test;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertInstanceOf;
import static org.junit.jupiter.api.Assertions.assertTrue;

class SerialHandlerTest {

    private final SerialHandler handler = new SerialHandler();

    @Test
    void isValidUidAccepts8HexChars() {
        var pat = java.util.regex.Pattern.compile("^[0-9a-fA-F]{8}$");
        assertTrue(pat.matcher("00a1B2c3").matches());
        assertTrue(pat.matcher("ABCDef01").matches());
        assertFalse(pat.matcher("abc").matches());
        assertFalse(pat.matcher("00a1B2c3ff").matches());
        assertFalse(pat.matcher("00a1B2cg").matches());
        assertFalse(pat.matcher("a1b2c3d4\n").matches());
    }

    @Test
    void parsesUid() {
        UidResponse r = assertInstanceOf(UidResponse.class, handler.parse("UID", "A1B2C3D4"));
        assertEquals("A1B2C3D4", r.uid());
        assertInstanceOf(UnknownResponse.class, handler.parse("UID", "??"));
    }

    @Test
    void parsesLocalGgaFix() {
        LocalResponse r = assertInstanceOf(LocalResponse.class, handler.parse(
                "L",
                "$GPGGA,123519,4807.038,N,01131.000,E,1,08,0.9,545.4,M,46.9,M,,*47"));
        assertEquals(48.1173, r.fix().latitude(), 0.001);
        assertInstanceOf(UnknownResponse.class, handler.parse("L", "ERROR"));
    }

    @Test
    void parsesDiscoveryNone() {
        assertInstanceOf(DiscoveryNoneResponse.class, handler.parse("D", "NONE"));
    }

    @Test
    void parsesDiscoveryWait() {
        DiscoveryWaitResponse r =
                assertInstanceOf(DiscoveryWaitResponse.class, handler.parse("D", "WAIT 3"));
        assertEquals(3, r.count());
    }

    @Test
    void parsesCompletedDiscoveryList() {
        DiscoveryCompleteResponse r = assertInstanceOf(DiscoveryCompleteResponse.class,
                handler.parse("D", "2 A1B2C3D4,-45 E5F6A7B8,-60"));
        assertEquals(2, r.count());
        assertEquals(2, r.devices().size());
        assertEquals("A1B2C3D4", r.devices().get(0).uid());
        assertEquals(-45, r.devices().get(0).rssi());
        assertEquals(-60, r.devices().get(1).rssi());
    }

    @Test
    void skipsMalformedEntries() {
        DiscoveryCompleteResponse r = assertInstanceOf(DiscoveryCompleteResponse.class,
                handler.parse("D", "2 A1B2C3D4,-45 bogus,,-60"));
        assertEquals(1, r.devices().size());
    }

    @Test
    void parsesPairAck() {
        PairAckResponse r = assertInstanceOf(PairAckResponse.class,
                handler.parse("R", "A1B2C3D4 &BEEF0001TACK"));
        assertEquals("A1B2C3D4", r.remoteId());
    }

    @Test
    void parsesVoltageResponse() {
        VoltageResponse r = assertInstanceOf(VoltageResponse.class,
                handler.parse("R", "A1B2C3D4 &BEEF0001V4200"));
        assertEquals(4200, r.millivolts());
    }

    @Test
    void parsesFullTrackerTelemetry() {
        String nmea = "$GPGGA,123519,4807.038,N,01131.000,E,1,08,0.9,545.4,M,46.9,M,,*47";
        RemoteResponse r = assertInstanceOf(RemoteResponse.class,
                handler.parse("R", "A1B2C3D4 " + nmea + " -42"));
        assertEquals("A1B2C3D4", r.remoteId());
        assertEquals(-42, r.rssi());
        assertEquals(48.1173, r.fix().latitude(), 0.001);
    }

    @Test
    void fallsBackToRemoteUidWhenNmeaCorrupt() {
        RemoteUIDResponse r = assertInstanceOf(RemoteUIDResponse.class,
                handler.parse("R", "A1B2C3D4 not-a-nmea -42"));
        assertEquals(-42, r.rssi());
        assertTrue(r.remoteId().equals("A1B2C3D4"));
    }

    @Test
    void parsesTwoPartUidRssi() {
        RemoteUIDResponse r = assertInstanceOf(RemoteUIDResponse.class,
                handler.parse("R", "A1B2C3D4 -30"));
        assertEquals("A1B2C3D4", r.remoteId());
    }

    @Test
    void controlCommands() {
        assertInstanceOf(CommandStatus.class, handler.parse("SCAN", "OK"));
        assertInstanceOf(CommandStatus.class, handler.parse("PAIR A1B2C3D4 434000000 9 4", "OK"));
        assertInstanceOf(CommandStatus.class, handler.parse("T &BEEF0001hello", "OK"));
        assertInstanceOf(CommandStatus.class, handler.parse("C 434200000 9 4", "OK"));
        assertInstanceOf(CommandStatus.class, handler.parse("SET s 10", "OK"));
        assertInstanceOf(CommandStatus.class, handler.parse("REBOOT", "OK"));
        assertInstanceOf(CommandStatus.class, handler.parse("FACTORY", "OK"));
    }

    @Test
    void getReturnsSettingResponse() {
        SettingResponse r = assertInstanceOf(SettingResponse.class, handler.parse("GET s", "10"));
        assertEquals("s", r.key());
        assertEquals(10, r.value());
    }

    @Test
    void unknownCommand() {
        assertInstanceOf(UnknownResponse.class, handler.parse("X", "hello"));
    }
}