package dev.simpletracker.desktop.ui;

import dev.simpletracker.model.DiscoveredDevice;
import dev.simpletracker.model.GpsFix;
import dev.simpletracker.model.ScanPhase;
import dev.simpletracker.model.TelemetryModel;
import dev.simpletracker.model.TrackerState;
import dev.simpletracker.state.TrackerProvider;
import javafx.application.Platform;
import javafx.collections.FXCollections;
import javafx.geometry.Insets;
import javafx.geometry.Pos;
import javafx.scene.control.Button;
import javafx.scene.control.ComboBox;
import javafx.scene.control.Label;
import javafx.scene.control.ProgressBar;
import javafx.scene.control.ScrollPane;
import javafx.scene.layout.BorderPane;
import javafx.scene.layout.GridPane;
import javafx.scene.layout.HBox;
import javafx.scene.layout.Priority;
import javafx.scene.layout.VBox;

import java.util.LinkedHashMap;
import java.util.Map;

/** Connection panel, discovered devices and live telemetry tiles. */
public final class OverviewView extends BorderPane {

    private final TrackerProvider provider;

    private final ComboBox<String> portCombo = new ComboBox<>();
    private final Button connectButton = new Button("Connect");
    private final Button scanButton = new Button("Start Scan");
    private final Button clearButton = new Button("Clear Devices");
    private final ProgressBar scanProgress = new ProgressBar(0);
    private final Label scanStatus = new Label();
    private final Label allocationErrorLabel = new Label();
    private final VBox scanProgressBox = new VBox(4, scanStatus, scanProgress);
    private final VBox deviceList = new VBox(10);
    private final Map<String, HBox> deviceRows = new LinkedHashMap<>();

    private final GridPane tiles = new GridPane();
    private final Map<String, DataTile> tilesByKey = new LinkedHashMap<>();

    public OverviewView(TrackerProvider provider) {
        this.provider = provider;
        getStyleClass().add("pane");

        createTiles();
        setLeft(sidebar());
        setCenter(tilesScroll());

        provider.addListener(this::refreshFromStateThread);
        refresh();
    }

    // --------------------------------------------------------------- sidebar

    private VBox sidebar() {
        VBox box = new VBox(12);
        box.setPrefWidth(430);
        box.setMaxWidth(470);
        box.setPadding(new Insets(0, 16, 0, 0));

        connectButton.setMaxWidth(Double.MAX_VALUE);
        connectButton.getStyleClass().add("button-primary");
        connectButton.setOnAction(e -> toggleConnection());

        scanButton.setMaxWidth(Double.MAX_VALUE);
        scanButton.setOnAction(e -> {
            if (provider.isScanning()) {
                provider.stopScan();
            } else {
                provider.startScan();
            }
        });

        clearButton.setMaxWidth(Double.MAX_VALUE);
        clearButton.setOnAction(e -> provider.clearDiscoveredDevices());

        portCombo.setMaxWidth(Double.MAX_VALUE);
        Button refreshPorts = new Button("Refresh");
        refreshPorts.setOnAction(e -> refreshPortsFromDevice());
        HBox portRow = new HBox(6, portCombo, refreshPorts);
        HBox.setHgrow(portCombo, Priority.ALWAYS);
        portRow.setMaxWidth(Double.MAX_VALUE);

        section("Connection").getStyleClass().add("section-title");
        scanButton.setMaxWidth(Double.MAX_VALUE);
        clearButton.setMaxWidth(Double.MAX_VALUE);

        scanStatus.getStyleClass().add("device-meta");
        scanProgress.setMaxWidth(Double.MAX_VALUE);
        scanProgressBox.setMaxWidth(Double.MAX_VALUE);
        scanProgressBox.setVisible(false);
        scanProgressBox.setManaged(false);

        allocationErrorLabel.getStyleClass().add("status-error");
        allocationErrorLabel.setWrapText(true);
        allocationErrorLabel.setVisible(false);
        allocationErrorLabel.setManaged(false);

        box.getChildren().addAll(
                section("Connection"),
                portRow,
                connectButton,
                section("Devices"),
                scanButton,
                scanProgressBox,
                clearButton,
                allocationErrorLabel,
                deviceScroll());

        return box;
    }

    private static Label section(String text) {
        Label label = new Label(text);
        label.getStyleClass().add("section-title");
        label.setPadding(new Insets(8, 0, 0, 0));
        return label;
    }

    private ScrollPane deviceScroll() {
        ScrollPane scroll = new ScrollPane(deviceList);
        scroll.setFitToWidth(true);
        scroll.setStyle("-fx-background-color: transparent;");
        VBox.setVgrow(scroll, Priority.ALWAYS);
        return scroll;
    }

    // --------------------------------------------------------------- tiles

    private void createTiles() {
        tiles.getStyleClass().add("tile-grid");
        String[][] defs = {
                {"fix", "Fix", null},
                {"satellites", "Satellites", null},
                {"latitude", "Latitude", "\u00b0"},
                {"longitude", "Longitude", "\u00b0"},
                {"altitude", "Altitude", "m"},
                {"distance", "Distance", "m"},
                {"bearing", "Bearing", "\u00b0"},
                {"elevation", "Elevation", "\u00b0"},
                {"vertical_velocity", "Vertical Velocity", "m/s"},
                {"rssi", "RSSI", "dBm"},
                {"packet_age", "Packet Age", "s"},
                {"remote_online", "Remote Online", null},
        };
        int i = 0;
        for (String[] def : defs) {
            DataTile tile = new DataTile(def[1], def[2]);
            tiles.add(tile, i % 3, i / 3);
            tilesByKey.put(def[0], tile);
            i++;
        }
    }

    private ScrollPane tilesScroll() {
        ScrollPane scroll = new ScrollPane(tiles);
        scroll.setFitToWidth(true);
        scroll.setStyle("-fx-background-color: transparent;");
        return scroll;
    }

    // --------------------------------------------------------------- actions

    private void toggleConnection() {
        if (provider.isConnected()) {
            provider.requestDisconnect();
        } else {
            String port = portCombo.getValue();
            if (port != null) {
                provider.selectPort(port);
                provider.requestConnect();
            }
        }
    }

    private void refreshPortsFromDevice() {
        java.util.List<String> ports = provider.availablePorts();
        if (!ports.equals(portCombo.getItems())) {
            String previous = portCombo.getValue();
            portCombo.setItems(FXCollections.observableArrayList(ports));
            if (previous != null && ports.contains(previous)) {
                portCombo.setValue(previous);
            } else if (portCombo.getValue() == null && !portCombo.getItems().isEmpty()) {
                portCombo.setValue(portCombo.getItems().get(0));
            }
        }
    }

    // --------------------------------------------------------------- refresh

    private void refreshFromStateThread() {
        Platform.runLater(this::refresh);
    }

    private void refresh() {
        TrackerState state = provider.state();
        boolean connected = provider.isConnected();
        boolean scanning = provider.isScanning();

        connectButton.setText(connected ? "Disconnect" : "Connect");
        connectButton.getStyleClass().removeAll("button-primary", "button-danger");
        connectButton.getStyleClass().add(connected ? "button-danger" : "button-primary");
        connectButton.setDisable(!connectable(connected, state));

        scanButton.setText(scanning ? "Stop Scan" : "Start Scan");
        scanButton.getStyleClass().removeAll("button-primary", "button-danger");
        scanButton.getStyleClass().add(scanning ? "button-danger" : "button-primary");
        scanButton.setDisable(!connected || state == TrackerState.PAIRING
                || state == TrackerState.TRACKING);

        scanProgressBox.setVisible(scanning);
        scanProgressBox.setManaged(scanning);
        if (scanning) {
            int found = provider.discoveredDevices().size();
            if (provider.scanPhase() == ScanPhase.CHANNEL_SWEEP) {
                int total = provider.channelScanTotal();
                int current = provider.channelScanCurrent();
                scanProgress.setProgress(total > 0 ? (double) current / total : 0);
                scanStatus.setText("Channel " + current + " of " + total
                        + " \u00b7 " + found + " found");
            } else {
                scanProgress.setProgress(ProgressBar.INDETERMINATE_PROGRESS);
                scanStatus.setText("Discovery \u00b7 " + found + " found");
            }
        }

        clearButton.setDisable(provider.discoveredDevices().isEmpty());

        String error = provider.allocationError();
        boolean showError = error != null && !error.isEmpty();
        allocationErrorLabel.setText(error == null ? "" : error);
        allocationErrorLabel.setVisible(showError);
        allocationErrorLabel.setManaged(showError);

        refreshPortsFromDevice();
        refreshDevices();

        TelemetryModel telemetry = provider.telemetry();
        GpsFix remoteFix = telemetry != null ? telemetry.remoteFix() : null;

        boolean hasFix = connected && remoteFix != null && Boolean.TRUE.equals(remoteFix.hasFix())
                && remoteFix.latitude() != null && remoteFix.longitude() != null;

        tile("fix").setGood(hasFix);
        tile("fix").setValue(hasFix ? "GPS FIX" : (connected ? "NO FIX" : "OFFLINE"));

        tile("satellites").setValue(remoteFix != null && remoteFix.numSatellites() != null
                ? String.valueOf(remoteFix.numSatellites()) : "\u2014");

        tile("latitude").setValue(formatLat(remoteFix != null ? remoteFix.latitude() : null));
        tile("longitude").setValue(formatLon(remoteFix != null ? remoteFix.longitude() : null));
        tile("altitude").setValue(remoteFix != null && remoteFix.altitude() != null
                ? String.format("%.1f", remoteFix.altitude()) : "\u2014");

        if (telemetry != null) {
            tile("distance").setValue(telemetry.distance() != null
                    ? String.format("%.0f", telemetry.distance()) : "\u2014");
            tile("bearing").setValue(telemetry.bearing() != null
                    ? String.format("%.0f\u00b0", telemetry.bearing()) : "\u2014");
            tile("elevation").setValue(telemetry.elevation() != null
                    ? String.format("%.1f\u00b0", telemetry.elevation()) : "\u2014");
            tile("vertical_velocity").setValue(telemetry.verticalVelocity() != null
                    ? String.format("%.1f", telemetry.verticalVelocity()) : "\u2014");
            tile("rssi").setValue(telemetry.rssi() + " dBm");
        }

        Double age = provider.lastPacketAge();
        tile("packet_age").setValue(age != null ? String.format("%.1f", age) : "\u2014");
        tile("packet_age").setGood(age == null || age < 10);

        boolean online = provider.isRemoteOnline();
        tile("remote_online").setValue(online ? "ONLINE" : "OFFLINE");
        tile("remote_online").setGood(online);
    }

    private boolean connectable(boolean connected, TrackerState state) {
        return connected
                || state == TrackerState.DISCONNECTED
                || (state == TrackerState.IDLE && provider.groundStationUid() == null);
    }

    private void refreshDevices() {
        Map<String, DiscoveredDevice> devices = provider.discoveredDevices();

        // remove rows for devices that vanished
        deviceRows.keySet().removeIf(uid -> !devices.containsKey(uid));
        deviceList.getChildren().clear();
        deviceRows.clear();

        if (devices.isEmpty()) {
            Label none = new Label("No devices found yet. Press \"Start Scan\".");
            none.getStyleClass().add("device-meta");
            deviceList.getChildren().add(none);
            return;
        }

        devices.forEach((uid, device) -> {
            HBox row = deviceRows.computeIfAbsent(uid, k -> createDeviceRow(device));
            updateDeviceRow(row, device);
            deviceList.getChildren().add(row);
        });
    }

    private HBox createDeviceRow(DiscoveredDevice device) {
        Label uidLabel = new Label();
        uidLabel.getStyleClass().add("device-uid");

        Label badge = new Label();
        badge.getStyleClass().add("badge");

        HBox header = new HBox(8, uidLabel, badge);
        header.setAlignment(Pos.CENTER_LEFT);

        Label meta = new Label();
        meta.getStyleClass().add("device-meta");

        Button track = new Button("Track");
        track.setOnAction(e -> provider.selectRemoteUID(uidLabel.getText()));

        VBox text = new VBox(3, header, meta);
        HBox.setHgrow(text, Priority.ALWAYS);

        HBox row = new HBox(10, text, track);
        row.setAlignment(Pos.CENTER_LEFT);
        row.getStyleClass().add("device-row");
        row.setMaxWidth(Double.MAX_VALUE);
        return row;
    }

    private void updateDeviceRow(HBox row, DiscoveredDevice device) {
        VBox text = (VBox) row.getChildren().get(0);

        HBox header = (HBox) text.getChildren().get(0);
        Label uidLabel = (Label) header.getChildren().get(0);
        uidLabel.setText(device.uid());

        Label badge = (Label) header.getChildren().get(1);
        badge.setText(device.isPaired() ? "PAIRED" : "NEW");
        badge.getStyleClass().removeAll("badge", "badge-unpaired");
        badge.getStyleClass().add(device.isPaired() ? "badge" : "badge-unpaired");

        Label meta = (Label) text.getChildren().get(1);
        String channel = device.channelName() != null ? device.channelName() : "CH\u2014";
        meta.setText(channel + "  \u00b7  RSSI " + device.rssi() + " dBm");

        Button track = (Button) row.getChildren().get(1);
        track.setText("Track");
        track.setDisable(!provider.isConnected());
    }

    private DataTile tile(String key) {
        return tilesByKey.get(key);
    }

    private static String formatLat(Double lat) {
        if (lat == null) {
            return "\u2014";
        }
        return String.format("%.5f\u00b0 %s", Math.abs(lat), lat < 0 ? "S" : "N");
    }

    private static String formatLon(Double lon) {
        if (lon == null) {
            return "\u2014";
        }
        return String.format("%.5f\u00b0 %s", Math.abs(lon), lon < 0 ? "W" : "E");
    }
}