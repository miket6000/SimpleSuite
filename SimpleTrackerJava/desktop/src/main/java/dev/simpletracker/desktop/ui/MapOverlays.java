package dev.simpletracker.desktop.ui;

import dev.simpletracker.logic.GeoUtils;
import dev.simpletracker.model.GpsFix;
import dev.simpletracker.model.TelemetryModel;
import javafx.geometry.Insets;
import javafx.geometry.Pos;
import javafx.scene.canvas.Canvas;
import javafx.scene.canvas.GraphicsContext;
import javafx.scene.control.Label;
import javafx.scene.layout.HBox;
import javafx.scene.layout.VBox;
import javafx.scene.paint.Color;
import javafx.scene.shape.StrokeLineCap;
import javafx.scene.text.Font;
import javafx.scene.text.FontWeight;
import javafx.scene.text.TextAlignment;

import java.util.Locale;

/**
 * Semi-transparent data overlays for the live map, ported from the Flutter app:
 * a bearing panel (compass rose with arrow, compass word, bearing and distance)
 * followed by V/S, RSSI and Altitude-delta info boxes. Rendered top-left over the
 * map and only shown once both ground-station and tracker fixes are available.
 */
public final class MapOverlays extends VBox {

    private static final String BOX_STYLE = "-fx-background-color: rgba(22, 27, 32, 0.8);"
            + " -fx-background-radius: 8;"
            + " -fx-effect: dropshadow(gaussian, rgba(0, 0, 0, 0.2), 4, 0, 0, 1);";

    private final CompassView compass = new CompassView();
    private final Label bearingLabel = new Label();
    private final Label distanceLabel = new Label();
    private final InfoOverlay vsOverlay = new InfoOverlay("V/S:");
    private final InfoOverlay rssiOverlay = new InfoOverlay("RSSI:");
    private final InfoOverlay altOverlay = new InfoOverlay("Alt:");

    public MapOverlays() {
        setSpacing(8);
        setPrefWidth(170);
        setMaxWidth(170);

        VBox bearingBox = new VBox(4, compass, bearingLabel, distanceLabel);
        bearingBox.setPadding(new Insets(8));
        bearingBox.setMinWidth(150);
        bearingBox.setStyle(BOX_STYLE);
        bearingLabel.setFont(Font.font("System", FontWeight.BOLD, 12));
        bearingLabel.setTextFill(Color.WHITE);
        distanceLabel.setFont(Font.font("System", FontWeight.SEMI_BOLD, 12));
        distanceLabel.setTextFill(Color.rgb(255, 255, 255, 0.7));

        getChildren().addAll(bearingBox, vsOverlay, rssiOverlay, altOverlay);
        setVisible(false);
    }

    /** Refresh the overlays from the latest telemetry; hidden until both fixes exist. */
    public void update(TelemetryModel telemetry) {
        boolean bothFixes = telemetry != null
                && hasPos(telemetry.remoteFix()) && hasPos(telemetry.localFix());
        if (!bothFixes) {
            setVisible(false);
            return;
        }
        setVisible(true);

        GpsFix remote = telemetry.remoteFix();
        GpsFix local = telemetry.localFix();

        Double bearing = GeoUtils.bearingBetween(
                local.latitude(), local.longitude(), remote.latitude(), remote.longitude());
        Double distance = GeoUtils.distanceBetween(
                local.latitude(), local.longitude(), remote.latitude(), remote.longitude());
        String compassText = GeoUtils.bearingToCompass(bearing);
        compass.setBearing(bearing != null ? bearing : 0);

        bearingLabel.setText((compassText != null ? compassText : "\u2014")
                + "  " + (bearing != null
                ? String.format(Locale.US, "%.1f\u00b0", bearing) : "\u2014"));

        if (distance == null) {
            distanceLabel.setText("\u2014");
        } else if (distance >= 1000) {
            distanceLabel.setText(String.format(Locale.US, "%.2f km", distance / 1000.0));
        } else {
            distanceLabel.setText(String.format(Locale.US, "%.0f m", distance));
        }

        Double verticalVelocity = telemetry.verticalVelocity();
        vsOverlay.setValue(verticalVelocity == null
                ? "\u2014"
                : signed(verticalVelocity) + String.format(Locale.US, "%.1f m/s", Math.abs(verticalVelocity)));

        int rssi = telemetry.rssi();
        rssiOverlay.setValue(rssi == 0 ? "\u2014" : rssi + " dBm");

        Double remoteAlt = remote.altitude();
        Double localAlt = local.altitude();
        if (remoteAlt != null && localAlt != null) {
            double diff = remoteAlt - localAlt;
            altOverlay.setValue(signed(diff) + String.format(Locale.US, "%.1f m", Math.abs(diff)));
        } else {
            altOverlay.setValue("\u2014");
        }
    }

    private static boolean hasPos(GpsFix fix) {
        return fix != null && fix.latitude() != null && fix.longitude() != null;
    }

    private static String signed(double value) {
        return value > 0 ? "+" : (value < 0 ? "\u2212" : "");
    }

    /** A label+value box matching the Flutter {@code InfoOverlay}. */
    private static final class InfoOverlay extends HBox {
        private final Label valueLabel = new Label();

        InfoOverlay(String label) {
            setSpacing(6);
            setAlignment(Pos.CENTER_LEFT);
            setPadding(new Insets(8, 12, 8, 12));
            setMinWidth(150);
            setStyle(BOX_STYLE);

            Label labelLabel = new Label(label);
            labelLabel.setFont(Font.font("System", FontWeight.BOLD, 12));
            labelLabel.setTextFill(Color.WHITE);

            valueLabel.setFont(Font.font("System", FontWeight.SEMI_BOLD, 12));
            valueLabel.setTextFill(Color.rgb(255, 255, 255, 0.85));

            getChildren().addAll(labelLabel, valueLabel);
        }

        void setValue(String value) {
            valueLabel.setText(value);
        }
    }

    /** Compass rose with a bearing arrow, ported from the Flutter {@code CompassPainter}. */
    private static final class CompassView extends Canvas {
        private static final Color CIRCLE_COLOR = Color.web("#e0e0e0");
        private static final Color TICK_COLOR = Color.web("#757575");
        private static final Color LETTER_COLOR = Color.web("#616161");
        private static final Color RED = Color.web("#f44336");
        private static final Color BLUE = Color.web("#2196f3");
        private static final String[] CARDINALS = {"N", "E", "S", "W"};

        CompassView() {
            super(72, 72);
        }

        void setBearing(double bearingDegrees) {
            GraphicsContext g = getGraphicsContext2D();
            g.clearRect(0, 0, getWidth(), getHeight());
            double cx = getWidth() / 2.0;
            double cy = getHeight() / 2.0;
            double r = getWidth() / 2.0 - 2;

            g.setStroke(CIRCLE_COLOR);
            g.setLineWidth(1.5);
            g.strokeOval(cx - r, cy - r, 2 * r, 2 * r);

            g.setTextAlign(TextAlignment.CENTER);
            for (int i = 0; i < CARDINALS.length; i++) {
                double rad = Math.toRadians(i * 90 - 90);
                double cos = Math.cos(rad);
                double sin = Math.sin(rad);

                g.setStroke(TICK_COLOR);
                g.setLineWidth(1.5);
                g.strokeLine(cx + (r - 6) * cos, cy + (r - 6) * sin, cx + r * cos, cy + r * sin);

                double labelRadius = r - 14;
                g.setFont(Font.font("System", FontWeight.BOLD, 9));
                g.setFill("N".equals(CARDINALS[i]) ? RED : LETTER_COLOR);
                g.fillText(CARDINALS[i],
                        cx + labelRadius * cos, cy + labelRadius * sin + 3);
            }

            double bearingRad = Math.toRadians(bearingDegrees - 90);
            double cos = Math.cos(bearingRad);
            double sin = Math.sin(bearingRad);
            double arrowLength = r - 18;
            double tipX = cx + arrowLength * cos;
            double tipY = cy + arrowLength * sin;

            g.setStroke(RED);
            g.setLineWidth(2.0);
            g.setLineCap(StrokeLineCap.ROUND);
            g.strokeLine(cx, cy, tipX, tipY);

            double headLength = 8.0;
            double headAngle = 0.4;
            g.setFill(RED);
            g.fillPolygon(new double[]{
                            tipX,
                            tipX - headLength * Math.cos(bearingRad - headAngle),
                            tipX - headLength * Math.cos(bearingRad + headAngle)},
                    new double[]{
                            tipY,
                            tipY - headLength * Math.sin(bearingRad - headAngle),
                            tipY - headLength * Math.sin(bearingRad + headAngle)},
                    3);

            g.setFill(BLUE);
            g.fillOval(cx - 3, cy - 3, 6, 6);
        }
    }
}