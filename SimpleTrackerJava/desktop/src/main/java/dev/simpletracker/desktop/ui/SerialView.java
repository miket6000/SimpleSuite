package dev.simpletracker.desktop.ui;

import dev.simpletracker.state.TrackerProvider;
import javafx.application.Platform;
import javafx.geometry.Insets;
import javafx.geometry.Pos;
import javafx.scene.control.Button;
import javafx.scene.control.Label;
import javafx.scene.control.ScrollPane;
import javafx.scene.control.TextArea;
import javafx.scene.control.TextField;
import javafx.scene.input.KeyCode;
import javafx.scene.layout.BorderPane;
import javafx.scene.layout.HBox;
import javafx.scene.layout.Priority;
import javafx.scene.layout.VBox;

import java.util.ArrayDeque;
import java.util.Deque;

/** Live serial log terminal with a raw command line. */
public final class SerialView extends BorderPane {

    private static final int MAX_HISTORY = 100;

    private final TrackerProvider provider;
    private final TextArea logArea = new TextArea();
    private final TextField input = new TextField();
    private final Deque<String> history = new ArrayDeque<>();
    private int historyIndex;

    public SerialView(TrackerProvider provider) {
        this.provider = provider;
        getStyleClass().add("pane");

        Label title = new Label("Serial Connection");
        title.getStyleClass().add("section-title");

        logArea.setEditable(false);
        logArea.setWrapText(true);
        logArea.getStyleClass().add("terminal");
        VBox.setVgrow(logArea, Priority.ALWAYS);
        logArea.setPrefRowCount(24);

        // Phase 6.5: the v1 raw-ASCII command line is gone — typed input
        // is no longer sent to the device (DBG frames stream instead).
        input.setDisable(true);
        input.setPromptText("v1 raw-ASCII terminal removed \u2013 DBG frames stream after DEBUG_MODE");
        input.getStyleClass().add("terminal-input");
        HBox.setHgrow(input, Priority.ALWAYS);

        Button send = new Button("Send");
        send.getStyleClass().add("button-primary");
        send.setDisable(true);
        send.setOnAction(e -> sendPending());

        Button clear = new Button("Clear");
        clear.setOnAction(e -> logArea.clear());

        HBox inputRow = new HBox(6, input, send, clear);
        inputRow.setAlignment(Pos.CENTER_LEFT);
        inputRow.setPadding(new Insets(10, 0, 0, 0));

        VBox center = new VBox(6, title, logArea, inputRow);
        setCenter(center);

        input.setOnKeyPressed(e -> {
            if (e.getCode() == KeyCode.ENTER) {
                sendPending();
            } else if (e.getCode() == KeyCode.UP) {
                navigateHistory(-1);
            } else if (e.getCode() == KeyCode.DOWN) {
                navigateHistory(1);
            }
        });

        provider.addListener(this::refreshFromStateThread);
        refresh();
    }

    private void sendPending() {
        String command = input.getText().trim();
        if (command.isEmpty()) {
            return;
        }
        // Phase 6.5: unreachable while input is disabled; kept for the
        // key-handler path only. Nothing is sent to the device.
        history.addFirst(command);
        if (history.size() > MAX_HISTORY) {
            history.removeLast();
        }
        historyIndex = 0;
        input.clear();
    }

    private void navigateHistory(int delta) {
        if (history.isEmpty()) {
            return;
        }
        historyIndex = Math.max(0, historyIndex + delta);
        if (historyIndex >= history.size()) {
            historyIndex = history.size() - 1;
        }
        input.setText((String) history.toArray()[history.size() - 1 - historyIndex]);
        input.positionCaret(input.getText().length());
    }

    private void refreshFromStateThread() {
        Platform.runLater(this::refresh);
    }

    private ScrollPane internalScroll;
    private ScrollPane scrollPane() {
        if (internalScroll == null) {
            internalScroll = (ScrollPane) logArea.lookup(".scroll-pane");
        }
        return internalScroll;
    }

    private void refresh() {
        boolean pinned = isPinned();
        StringBuilder sb = new StringBuilder();
        for (String line : provider.logs()) {
            sb.append(line).append('\n');
        }
        if (!sb.toString().equals(logArea.getText())) {
            logArea.setText(sb.toString());
        }
        if (pinned) {
            logArea.setScrollTop(Double.MAX_VALUE);
        }
    }

    private boolean isPinned() {
        ScrollPane sp = scrollPane();
        if (sp == null) {
            return true;
        }
        double vmax = sp.getVmax();
        return vmax == 0 || sp.getVvalue() >= vmax - 1.0;
    }
}