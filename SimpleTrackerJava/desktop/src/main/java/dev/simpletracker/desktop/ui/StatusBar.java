package dev.simpletracker.desktop.ui;

import dev.simpletracker.model.TelemetryModel;
import dev.simpletracker.model.TrackerState;
import dev.simpletracker.state.TrackerProvider;
import javafx.application.Platform;
import javafx.scene.Node;
import javafx.scene.control.Label;
import javafx.scene.layout.HBox;
import javafx.scene.layout.Region;
import javafx.scene.paint.Color;
import javafx.scene.shape.Circle;

/** Top bar showing connection state, selected ports and live signal info. */
public final class StatusBar extends HBox {

    private final Circle dot = new Circle(7);
    private final Label stateLabel = new Label();
    private final Label portValue = new Label();
    private final Label uidValue = new Label();
    private final Label remoteValue = new Label();
    private final Label rssiValue = new Label();
    private final Label ageValue = new Label();
    private final TrackerProvider provider;

    public StatusBar(TrackerProvider provider) {
        this.provider = provider;
        getStyleClass().add("status-bar");
        setSpacing(14);

        HBox stateBox = new HBox(8, dot, stateLabel);
        stateLabel.getStyleClass().add("status-value");
        stateBox.setAlignment(javafx.geometry.Pos.CENTER_LEFT);

        getChildren().addAll(
                stateBox,
                separator(),
                field("GS Port", portValue),
                separator(),
                field("GS UID", uidValue),
                separator(),
                field("Remote", remoteValue),
                separator(),
                field("RSSI", rssiValue),
                separator(),
                field("Packet Age", ageValue));

        provider.addListener(this::refreshFromStateThread);
    }

    private void refreshFromStateThread() {
        Platform.runLater(this::refresh);
    }

    private void refresh() {
        TrackerState state = provider.state();
        dot.setFill(stateColor(state));
        stateLabel.setText(state.displayName());

        portValue.setText(provider.selectedPort() != null ? provider.selectedPort() : "\u2014");
        uidValue.setText(provider.groundStationUid() != null ? provider.groundStationUid() : "\u2014");

        String remote = provider.selectedRemoteUID();
        remoteValue.setText(remote != null ? remote : "\u2014");

        TelemetryModel telemetry = provider.telemetry();
        rssiValue.setText(telemetry != null ? telemetry.rssi() + " dBm" : "\u2014");

        Double age = provider.lastPacketAge();
        if (age != null) {
            ageValue.setText(String.format("%.1f s", age));
        } else {
            ageValue.setText("\u2014");
        }
    }

    private static Color stateColor(TrackerState state) {
        return switch (state) {
            case DISCONNECTED -> Color.web("#8f3b3b");
            case CONNECTING -> Color.web("#c99725");
            case IDLE, SCANNING -> Color.web("#4a9eff");
            case PAIRING, TRACKING -> Color.web("#2f7d3f");
        };
    }

    private static Node field(String name, Label value) {
        Label nameLabel = new Label(name);
        nameLabel.getStyleClass().add("status-label");
        value.getStyleClass().addAll("status-label", "status-value");
        HBox box = new HBox(6, nameLabel, value);
        box.setAlignment(javafx.geometry.Pos.CENTER_LEFT);
        return box;
    }

    private static Region separator() {
        Region r = new Region();
        r.getStyleClass().add("status-separator");
        return r;
    }
}