package dev.simpletracker.logic;

import dev.simpletracker.model.GpsFix;
import dev.simpletracker.model.TrackerData;
import dev.simpletracker.model.TrackerData.CommandStatus;
import dev.simpletracker.model.TrackerData.DiscoveryCompleteResponse;
import dev.simpletracker.model.TrackerData.DiscoveryNoneResponse;
import dev.simpletracker.model.TrackerData.DiscoveryWaitResponse;
import dev.simpletracker.model.TrackerData.LocalResponse;
import dev.simpletracker.model.TrackerData.PairAckResponse;
import dev.simpletracker.model.TrackerData.RemoteResponse;
import dev.simpletracker.model.TrackerData.RemoteUIDResponse;
import dev.simpletracker.model.TrackerData.ScanResult;
import dev.simpletracker.model.TrackerData.SettingResponse;
import dev.simpletracker.model.TrackerData.UidResponse;
import dev.simpletracker.model.TrackerData.UnknownResponse;
import dev.simpletracker.model.TrackerData.VoltageResponse;

import java.util.ArrayList;
import java.util.List;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * Parses a raw serial response into a typed {@link TrackerData} value,
 * driven by the originating command. Ported from
 * {@code lib/logic/serial_handler.dart}.
 */
public final class SerialHandler {

    private static final Pattern UID_PATTERN = Pattern.compile("^[0-9a-fA-F]{8}$");
    private static final Pattern VOLTAGE_PATTERN =
            Pattern.compile("^([0-9a-fA-F]{8})\\s+&[0-9a-fA-F]{8}V(\\d+)$");

    /** A valid 32-bit hex UID is exactly 8 hex chars. */
    private static boolean isValidUid(String s) {
        return s != null && UID_PATTERN.matcher(s).matches();
    }

    /**
     * @param command  the command the response answers
     * @param response the raw (already newline-trimmed) response line
     * @return a typed {@link TrackerData} value, or {@link UnknownResponse}
     */
    public Object parse(String command, String response) {
        if (response == null) {
            response = "";
        }

        // UID command: returns 8-char hex UID
        if ("UID".equals(command)) {
            String trimmed = response.trim();
            return isValidUid(trimmed) ? new UidResponse(trimmed) : new UnknownResponse(response);
        }

        // L command: local GPS NMEA sentence
        if ("L".equals(command)) {
            GpsFix fix = GpsParser.parseGga(response);
            return fix != null ? new LocalResponse(fix) : new UnknownResponse(response);
        }

        // D command: discovery poll results
        if ("D".equals(command)) {
            String trimmed = response.trim();

            // No scan initiated
            if ("NONE".equals(trimmed)) {
                return new DiscoveryNoneResponse();
            }

            // Scan in progress: "WAIT <count>"
            if (trimmed.startsWith("WAIT")) {
                String[] parts = trimmed.split(" ");
                int count = parts.length > 1 ? parseIntSafe(parts[1], 0) : 0;
                return new DiscoveryWaitResponse(count);
            }

            // Scan complete: "<count> <uid1>,<rssi1> <uid2>,<rssi2> ..."
            String[] parts = trimmed.split(" ");
            Integer count = parseIntSafe(parts[0], null);
            if (count != null && count >= 0) {
                List<ScanResult> devices = new ArrayList<>();
                for (int i = 1; i < parts.length; i++) {
                    String[] pair = parts[i].split(",");
                    if (pair.length == 2) {
                        Integer rssi = parseIntSafe(pair[1], null);
                        if (rssi != null && isValidUid(pair[0])) {
                            devices.add(new ScanResult(pair[0], rssi));
                        }
                    }
                }
                return new DiscoveryCompleteResponse(count, devices);
            }

            return new UnknownResponse(response);
        }

        // R command: read last received LoRa message
        if ("R".equals(command)) {
            String trimmed = response.trim();
            if (trimmed.isEmpty()) {
                return new UnknownResponse(response);
            }

            // Check for PAIR ACK: "<tracker_uid> &<gs_uid>TACK"
            if (trimmed.contains("TACK")) {
                String[] parts = trimmed.split(" ");
                if (parts.length > 0 && isValidUid(parts[0])) {
                    return new PairAckResponse(parts[0]);
                }
            }

            // Check for voltage response: "<tracker_uid> &<gs_uid>V<millivolts>"
            Matcher voltage = VOLTAGE_PATTERN.matcher(trimmed);
            if (voltage.matches()) {
                return new VoltageResponse(voltage.group(1), parseIntSafe(voltage.group(2), 0));
            }

            // GPS tracking data: "<tracker_uid> <NMEA_sentence> <rssi>"
            String[] parts = trimmed.split(" ");
            if (parts.length >= 3 && isValidUid(parts[0])) {
                String id = parts[0];
                Integer rssi = parseIntSafe(parts[parts.length - 1], null);
                if (rssi != null) {
                    // NMEA sentence is everything between UID and RSSI
                    String nmeaStr = String.join(" ",
                            java.util.Arrays.copyOfRange(parts, 1, parts.length - 1));
                    GpsFix fix = GpsParser.parseGga(nmeaStr);
                    if (fix != null) {
                        return new RemoteResponse(id, fix, rssi);
                    }
                    // NMEA parse failed (checksum error, non-GGA, etc.).
                    // Still return the UID and RSSI so the UI stays updated.
                    return new RemoteUIDResponse(id, rssi);
                }
            }

            // Also handle 2-part responses: "<uid> <rssi>" (no NMEA)
            if (parts.length == 2 && isValidUid(parts[0])) {
                Integer rssi = parseIntSafe(parts[1], null);
                if (rssi != null) {
                    return new RemoteUIDResponse(parts[0], rssi);
                }
            }

            return new UnknownResponse(response);
        }

        // SCAN command: returns OK
        if ("SCAN".equals(command)) {
            return new CommandStatus(response.trim());
        }

        // PAIR command: returns OK or ERR
        if (command.startsWith("PAIR")) {
            return new CommandStatus(response.trim());
        }

        // T command (raw transmit): returns OK or ERR
        if (command.startsWith("T ")) {
            return new CommandStatus(response.trim());
        }

        // C command (channel switch): returns OK or ERR
        if (command.startsWith("C ")) {
            return new CommandStatus(response.trim());
        }

        // GET command
        if (command.startsWith("GET ")) {
            String key = command.split(" ")[command.split(" ").length - 1];
            Integer value = parseIntSafe(response.trim(), null);
            return value != null ? new SettingResponse(key, value) : new UnknownResponse(response);
        }

        // SET command
        if (command.startsWith("SET ")) {
            return new CommandStatus(response.trim());
        }

        // REBOOT
        if ("REBOOT".equals(command)) {
            return new CommandStatus(response.trim());
        }

        // FACTORY
        if ("FACTORY".equals(command)) {
            return new CommandStatus(response.trim());
        }

        return new UnknownResponse(response);
    }

    private static Integer parseIntSafe(String s, Integer fallback) {
        try {
            return Integer.parseInt(s.trim());
        } catch (Exception e) {
            return fallback;
        }
    }
}