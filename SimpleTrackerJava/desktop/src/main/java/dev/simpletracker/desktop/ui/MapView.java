package dev.simpletracker.desktop.ui;

import dev.simpletracker.desktop.map.QrUtils;
import dev.simpletracker.desktop.map.SlippyMapPane;
import dev.simpletracker.desktop.map.TileCache;
import dev.simpletracker.desktop.map.TileLayer;
import dev.simpletracker.model.GpsFix;
import dev.simpletracker.model.TelemetryModel;
import dev.simpletracker.state.TrackerProvider;
import javafx.application.Platform;
import javafx.geometry.Insets;
import javafx.geometry.Pos;
import javafx.scene.control.Button;
import javafx.scene.control.ComboBox;
import javafx.scene.control.Label;
import javafx.scene.image.Image;
import javafx.scene.image.ImageView;
import javafx.scene.layout.BorderPane;
import javafx.scene.layout.HBox;
import javafx.scene.layout.Priority;
import javafx.scene.layout.StackPane;
import javafx.scene.layout.VBox;
import javafx.scene.paint.Color;

import java.awt.Desktop;
import java.net.URI;
import java.nio.file.Files;
import java.nio.file.Path;

/** Live map tab: slippy map with local/remote markers, QR link and overlays. */
public final class MapView extends BorderPane {

    private final TrackerProvider provider;
    private final SlippyMapPane map;
    private final MapOverlays overlays = new MapOverlays();
    private final Label infoLabel = new Label();
    private final ImageView qrImage = new ImageView();
    private final Label linkLabel = new Label();

    private final Color remoteColor = Color.web("#e04848");
    private final Color localColor = Color.web("#2f7d3f");
    private final Button openLinkButton = new Button("Open in Browser");

    private String lastQrText;
    private boolean autoCentered;

    public MapView(TrackerProvider provider) {
        this.provider = provider;
        getStyleClass().add("pane");

        Path tileRoot = Path.of(System.getProperty("user.home"), ".simpletracker", "tiles");
        try {
            Files.createDirectories(tileRoot);
        } catch (Exception ignored) {
            // cache disabled if the dir cannot be created
        }
        map = new SlippyMapPane(new TileCache(tileRoot));

        // Semi-transparent data overlays (bearing panel + V/S, RSSI, Alt) sit on
        // top-left of the map; mouse-transparent so the map keeps pan control.
        overlays.setMouseTransparent(true);
        StackPane mapStack = new StackPane(map, overlays);
        StackPane.setAlignment(overlays, Pos.TOP_LEFT);
        StackPane.setMargin(overlays, new Insets(8));

        BorderPane mapWrap = new BorderPane(mapStack);
        infoLabel.getStyleClass().add("device-meta");
        VBox infoBox = new VBox(infoLabel);
        infoBox.setPickOnBounds(false);
        BorderPane.setMargin(infoBox, new Insets(10));
        mapWrap.setBottom(infoBox);
        mapWrap.setStyle("-fx-background-color: #14181c; -fx-border-color: #232a31; -fx-border-radius: 6;");
        HBox.setHgrow(mapWrap, Priority.ALWAYS);

        setTop(toolbar());
        setCenter(mapWrap);
        BorderPane.setMargin(mapWrap, new Insets(10, 10, 4, 10));
        setRight(qrPanel());

        provider.addListener(this::refreshFromStateThread);
        refresh();
    }

    private HBox toolbar() {
        ComboBox<TileLayer> layerCombo = new ComboBox<>();
        layerCombo.getItems().addAll(TileLayer.values());
        layerCombo.setValue(map.layer());
        layerCombo.setOnAction(e -> map.setLayer(layerCombo.getValue()));

        Button zoomIn = new Button("+");
        zoomIn.setOnAction(e -> map.setZoom(map.zoom() + 1));
        Button zoomOut = new Button("\u2212");
        zoomOut.setOnAction(e -> map.setZoom(map.zoom() - 1));

        Button centerRemote = new Button("Remote");
        centerRemote.setOnAction(e -> centerOnRemote());
        Button centerLocal = new Button("Local");
        centerLocal.setOnAction(e -> centerOnLocal());

        HBox box = new HBox(6, layerCombo, zoomIn, zoomOut,
                separatorButton(), centerRemote, centerLocal);
        box.setAlignment(Pos.CENTER_LEFT);
        box.setPadding(new Insets(0, 10, 6, 10));
        return box;
    }

    private static Button separatorButton() {
        Button b = new Button("|");
        b.setDisable(true);
        b.setOpacity(0.4);
        return b;
    }

    private VBox qrPanel() {
        VBox box = new VBox(6);
        box.setPadding(new Insets(10));
        box.setStyle("-fx-background-color: #161b20; -fx-border-color: #232a31; -fx-border-radius: 6;");

        Label title = new Label("Tracking Link");
        title.getStyleClass().add("section-title");

        qrImage.setFitWidth(176);
        qrImage.setFitHeight(176);
        qrImage.setPreserveRatio(true);

        linkLabel.getStyleClass().add("device-meta");
        linkLabel.setWrapText(true);
        linkLabel.setMaxWidth(220);

        openLinkButton.setMaxWidth(Double.MAX_VALUE);
        openLinkButton.setOnAction(e -> openLink());
        openLinkButton.setDisable(true);

        box.getChildren().addAll(title, qrImage, linkLabel, openLinkButton);
        box.getStyleClass().add("qr-panel");
        return box;
    }

    private static String linkFor(double lat, double lon) {
        return String.format(java.util.Locale.US,
                "https://maps.google.com/?q=%.6f,%.6f", lat, lon);
    }

    private void openLink() {
        if (lastQrText == null) {
            return;
        }
        try {
            if (Desktop.isDesktopSupported()) {
                Desktop.getDesktop().browse(URI.create(lastQrText));
            }
        } catch (Exception e) {
            infoLabel.setText("Cannot open browser: " + e.getMessage());
        }
    }

    private void centerOnRemote() {
        GpsFix fix = remoteFix();
        if (fix != null && fix.latitude() != null) {
            map.setCenter(fix.latitude(), fix.longitude());
        } else {
            infoLabel.setText("No tracker fix yet \u2014 waiting for GPS lock");
        }
    }

    private void centerOnLocal() {
        GpsFix fix = localFix();
        if (fix != null && fix.latitude() != null) {
            map.setCenter(fix.latitude(), fix.longitude());
        } else {
            infoLabel.setText("No ground-station fix yet \u2014 waiting for GPS lock");
        }
    }

    private GpsFix remoteFix() {
        return provider.telemetry() != null ? provider.telemetry().remoteFix() : null;
    }

    private GpsFix localFix() {
        return provider.telemetry() != null ? provider.telemetry().localFix() : null;
    }

    private void refreshFromStateThread() {
        Platform.runLater(this::refresh);
    }

    /** Drives the map from the app's 1 Hz UI timer as well as serial events. */
    public void tick() {
        if (!Platform.isFxApplicationThread()) {
            Platform.runLater(this::refresh);
        } else {
            refresh();
        }
    }

    private void refresh() {
        try {
            refreshInternal();
        } catch (Throwable t) {
            UiErrorLog.record("MapView.refresh failed", t);
            infoLabel.setText("Map error: " + t);
        }
    }

    private void refreshInternal() {
        GpsFix remote = remoteFix();
        GpsFix local = localFix();

        // On the first fix, bring the map home like the Flutter app: prefer the
        // ground station position, fall back to the remote tracker.
        if (!autoCentered) {
            GpsFix center = local != null ? local : remote;
            if (center != null && center.latitude() != null) {
                map.setZoom(16);
                map.setCenter(center.latitude(), center.longitude());
                autoCentered = true;
                UiErrorLog.record("auto-centered to " + center.latitude() + "," + center.longitude(), null);
            }
        }

        if (remote != null && remote.latitude() != null) {
            map.addMarker(new SlippyMapPane.Marker(
                    "remote", remote.latitude(), remote.longitude(), remoteColor, true, "Tracker"));
        } else {
            map.removeMarker("remote");
        }
        if (local != null && local.latitude() != null) {
            map.addMarker(new SlippyMapPane.Marker(
                    "local", local.latitude(), local.longitude(), localColor, true, "Ground"));
        }

        TelemetryModel telemetry = provider.telemetry();
        overlays.update(telemetry);
        if (telemetry != null) {
            StringBuilder sb = new StringBuilder();
            if (telemetry.distance() != null) {
                sb.append("Distance ").append(String.format("%.0f m", telemetry.distance()));
            }
            if (telemetry.bearing() != null) {
                if (!sb.isEmpty()) {
                    sb.append("  \u00b7  ");
                }
                sb.append("Bearing ").append(String.format("%.0f\u00b0", telemetry.bearing()));
            }
            if (telemetry.elevation() != null) {
                if (!sb.isEmpty()) {
                    sb.append("  \u00b7  ");
                }
                sb.append(String.format("%.0f\u00b0 elev", telemetry.elevation()));
            }
            infoLabel.setText(sb.isEmpty() ? "Waiting for fixes\u2026" : sb.toString());

            if (remote != null && remote.latitude() != null) {
                String link = linkFor(remote.latitude(), remote.longitude());
                if (!link.equals(lastQrText)) {
                    lastQrText = link;
                    Image qr = QrUtils.generate(link, 176);
                    qrImage.setImage(qr);
                    linkLabel.setText(link);
                    openLinkButton.setDisable(false);
                }
            }
        } else {
            infoLabel.setText("Waiting for fixes\u2026");
        }
    }
}