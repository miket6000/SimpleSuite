package dev.simpletracker.desktop.ui;

import javafx.beans.binding.Bindings;
import javafx.beans.property.DoubleProperty;
import javafx.beans.property.SimpleDoubleProperty;
import javafx.geometry.Pos;
import javafx.scene.Cursor;
import javafx.scene.Node;
import javafx.scene.control.Button;
import javafx.scene.control.Label;
import javafx.scene.layout.Region;
import javafx.scene.layout.StackPane;
import javafx.scene.layout.VBox;

/**
 * A labelled stat card (label + large value + optional unit). In edit mode it
 * also shows a remove button (top-right) and a resize handle (bottom-right).
 * The value/label fonts scale up with the card's pixel size, which the grid
 * derives from the placement's span.
 */
public final class DataTile extends StackPane {

    private static final double BASE_VALUE_FONT = 26;
    private static final double BASE_META_FONT = 14;
    private static final double MAX_SCALE = 3;

    private final TileType type;
    private final Label valueLabel = new Label("\u2014");
    private final Button removeButton = new Button("\u00d7");
    private final Region resizeHandle = new Region();
    private final DoubleProperty fontScale = new SimpleDoubleProperty(1);
    private boolean good = true;

    public DataTile(TileType type) {
        this.type = type;
        getStyleClass().add("tile");

        Label labelNode = new Label(type.title());
        labelNode.getStyleClass().add("tile-label");
        bindMetaFont(labelNode);

        valueLabel.getStyleClass().add("tile-value");
        valueLabel.setWrapText(true);
        valueLabel.styleProperty().bind(Bindings.concat(
                "-fx-font-size: ", fontScale.multiply(BASE_VALUE_FONT).asString("%.0f"), "px;"));

        VBox valueBox = new VBox(2, valueLabel);
        if (type.unit() != null && !type.unit().isEmpty()) {
            Label unitNode = new Label(type.unit());
            unitNode.getStyleClass().add("tile-unit");
            bindMetaFont(unitNode);
            valueBox.getChildren().add(unitNode);
        }

        VBox content = new VBox(0, labelNode, valueBox);
        content.maxWidthProperty().bind(widthProperty().subtract(32)); // CSS padding 16 left/right
        StackPane.setAlignment(content, Pos.TOP_LEFT);

        removeButton.getStyleClass().add("tile-remove");
        StackPane.setAlignment(removeButton, Pos.TOP_RIGHT);

        resizeHandle.getStyleClass().add("tile-resize-handle");
        resizeHandle.setPrefSize(14, 14);
        // Plain Regions have unbounded max size, and StackPane stretches children
        // to fill its area - without this cap the handle would cover the whole tile
        // (hiding the content and the remove button) whenever it becomes visible.
        resizeHandle.setMaxSize(14, 14);
        resizeHandle.setCursor(Cursor.SE_RESIZE);
        StackPane.setAlignment(resizeHandle, Pos.BOTTOM_RIGHT);

        getChildren().addAll(content, removeButton, resizeHandle);

        // Content scales with the tile's pixel size (the grid drives it).
        fontScale.bind(Bindings.createDoubleBinding(() -> {
            double area = getWidth() > 0 && getHeight() > 0
                    ? (getWidth() * getHeight()) / (TileGridView.CELL_W * TileGridView.CELL_H)
                    : 1;
            return Math.max(1, Math.min(MAX_SCALE, Math.sqrt(area)));
        }, widthProperty(), heightProperty()));

        setGood(true);
        setEditable(false);
    }

    public TileType type() {
        return type;
    }

    public String key() {
        return type.key();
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

    /** The bottom-right grip the grid attaches resize handlers to. */
    public Node resizeHandle() {
        return resizeHandle;
    }

    public void setOnRemove(Runnable handler) {
        removeButton.setOnAction(e -> handler.run());
    }

    /** Show edit chrome and switch to the "picked up" cursor. */
    public void setEditable(boolean editable) {
        removeButton.setVisible(editable);
        resizeHandle.setVisible(editable);
        setCursor(editable ? Cursor.MOVE : null);
        getStyleClass().remove("tile-edit");
        if (editable) {
            getStyleClass().add("tile-edit");
        }
    }

    private void bindMetaFont(Label node) {
        // Meta text grows more slowly than the value so it stays balanced.
        node.styleProperty().bind(Bindings.concat(
                "-fx-font-size: ",
                fontScale.subtract(1).multiply(0.4).add(1).multiply(BASE_META_FONT).asString("%.0f"),
                "px;"));
    }
}
