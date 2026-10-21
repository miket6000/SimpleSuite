package dev.simpletracker.desktop.ui;

import javafx.scene.control.Label;
import javafx.scene.layout.VBox;

/** A labelled stat card (label + large value + optional unit). */
public final class DataTile extends VBox {

    private final Label valueLabel = new Label("\u2014");
    private boolean good = true;

    public DataTile(String label, String unit) {
        getStyleClass().add("tile");

        Label labelNode = new Label(label);
        labelNode.getStyleClass().add("tile-label");

        valueLabel.getStyleClass().add("tile-value");

        VBox valueBox = new VBox(2, valueLabel);
        if (unit != null && !unit.isEmpty()) {
            Label unitNode = new Label(unit);
            unitNode.getStyleClass().add("tile-unit");
            valueBox = new VBox(2, valueLabel, unitNode);
        }

        getChildren().addAll(labelNode, valueBox);
        setGood(true);
    }

    public void setValue(String text) {
        valueLabel.setText(text);
    }

    public void setGood(boolean good) {
        this.good = good;
        getStyleClass().removeAll("tile-good", "tile-bad");
        getStyleClass().add(good ? "tile-good" : "tile-bad");
    }

    public boolean isGood() {
        return good;
    }
}