package dev.simpletracker.desktop.ui;

import dev.simpletracker.model.ChannelPreset;
import dev.simpletracker.model.Setting;
import dev.simpletracker.service.SettingsService;
import dev.simpletracker.state.TrackerProvider;
import javafx.application.Platform;
import javafx.geometry.Insets;
import javafx.geometry.Pos;
import javafx.scene.control.Button;
import javafx.scene.control.ComboBox;
import javafx.scene.control.Label;
import javafx.scene.control.ProgressIndicator;
import javafx.scene.control.ScrollPane;
import javafx.scene.control.TextField;
import javafx.scene.layout.BorderPane;
import javafx.scene.layout.HBox;
import javafx.scene.layout.Priority;
import javafx.scene.layout.Region;
import javafx.scene.layout.VBox;

import java.util.LinkedHashMap;
import java.util.Map;

/**
 * Device settings tab (port of {@code settings_screen.dart}): channel preset
 * dropdown, one row per setting (dropdown for options, numeric field for
 * raw values), plus Upload and Factory Reset.
 */
public final class SettingsView extends BorderPane {

    private final TrackerProvider provider;

    private final ComboBox<String> presetCombo = new ComboBox<>();
    private final Map<String, SettingRowState> rows = new LinkedHashMap<>();
    private final Button uploadButton = new Button("Upload Settings");
    private final Button resetButton = new Button("Factory Reset");
    private final Label statusLabel = new Label("Settings load from the device on connect.");
    private final ProgressIndicator spinner = new ProgressIndicator();
    private boolean uploading;

    public SettingsView(TrackerProvider provider) {
        this.provider = provider;
        getStyleClass().add("pane");

        Label title = new Label("Settings");
        title.getStyleClass().add("section-title");

        VBox body = new VBox(12);
        body.setMaxWidth(920);
        body.setPadding(new Insets(12, 12, 28, 12));

        body.getChildren().add(presetSection());

        for (Setting setting : provider.settings().values()) {
            SettingRowState row = new SettingRowState(setting);
            rows.put(setting.commandChar(), row);
            body.getChildren().add(row.node());
        }

        body.getChildren().add(buttonBar());

        ScrollPane scroll = new ScrollPane(body);
        scroll.setFitToWidth(true);
        scroll.setStyle("-fx-background-color: transparent;");
        setCenter(scroll);
        setCenterWrapper(scroll);

        provider.addListener(this::refreshFromStateThread);
        refresh();
    }

    private void setCenterWrapper(ScrollPane scroll) {
        VBox wrapper = new VBox(scroll);
        wrapper.setAlignment(Pos.TOP_CENTER);
        VBox.setVgrow(scroll, Priority.ALWAYS);
        setCenter(wrapper);
    }

    // --------------------------------------------------------------- sections

    private VBox presetSection() {
        Label label = new Label("Channel Preset");
        label.getStyleClass().add("section-title");

        for (ChannelPreset preset : SettingsService.CHANNEL_PRESETS) {
            presetCombo.getItems().add(preset.name());
        }
        presetCombo.setPromptText("Select Channel");
        presetCombo.setMaxWidth(380);
        presetCombo.setOnAction(e -> applyPreset());

        Label hint = new Label("Overwrites the frequency, spread factor, "
                + "bandwidth and coding-rate rows before upload.");
        hint.getStyleClass().add("device-meta");

        VBox box = new VBox(6, label, presetCombo, hint);
        box.setPadding(new Insets(0, 0, 8, 0));
        return box;
    }

    private void applyPreset() {
        String name = presetCombo.getValue();
        if (name == null) {
            return;
        }
        for (ChannelPreset preset : SettingsService.CHANNEL_PRESETS) {
            if (preset.name().equals(name)) {
                provider.applyChannelPreset(preset);
                statusLabel.setText("Preset " + preset.name() + " applied to rows \u2014 press Upload to send.");
                return;
            }
        }
    }

    private HBox buttonBar() {
        uploadButton.getStyleClass().add("button-primary");
        uploadButton.setPrefWidth(280);
        uploadButton.setOnAction(e -> upload());

        resetButton.getStyleClass().add("button-danger");
        resetButton.setOnAction(e -> {
            // Phase 6.5: FACTORY is NOT_SUPPORTED in v2 (caps bit 2 = 0);
            // settings are volatile.
            statusLabel.setText("Factory reset is not supported in v2 "
                    + "(settings are volatile).");
        });

        spinner.setPrefSize(16, 16);
        spinner.setVisible(false);

        statusLabel.getStyleClass().add("device-meta");
        HBox.setHgrow(statusLabel, Priority.ALWAYS);

        HBox bar = new HBox(12, resetButton, uploadButton, spinner, spacer(), statusLabel);
        bar.setAlignment(Pos.CENTER_LEFT);
        bar.setMaxWidth(Double.MAX_VALUE);
        return bar;
    }

    private static Region spacer() {
        Region r = new Region();
        HBox.setHgrow(r, Priority.ALWAYS);
        r.setMinWidth(10);
        return r;
    }

    // --------------------------------------------------------------- actions

    private void upload() {
        if (uploading || !provider.isConnected()) {
            return;
        }
        uploading = true;
        spinner.setVisible(true);
        uploadButton.setDisable(true);
        statusLabel.setText("Uploading\u2026");

        // Blocking upload must not stall the FX thread: run it on a worker.
        Thread worker = new Thread(() -> {
            boolean ok = provider.uploadSettings();
            Platform.runLater(() -> {
                uploading = false;
                spinner.setVisible(false);
                uploadButton.setDisable(false);
                statusLabel.setText(ok ? "Settings uploaded."
                        : "Some settings failed \u2014 check the terminal log.");
            });
        }, "settings-uploader");
        worker.setDaemon(true);
        worker.start();
    }

    // --------------------------------------------------------------- refresh

    private void refreshFromStateThread() {
        Platform.runLater(this::refresh);
    }

    private void refresh() {
        boolean connected = provider.isConnected();
        resetButton.setDisable(!connected);
        uploadButton.setDisable(!connected || uploading);
        presetCombo.setDisable(false);

        for (Setting setting : provider.settings().values()) {
            SettingRowState row = rows.get(setting.commandChar());
            if (row != null) {
                row.refresh();
            }
        }
    }

    // --------------------------------------------------------------- row state

    private static final class SettingRowState {
        private final Setting setting;
        private final ComboBox<String> combo = new ComboBox<>();
        private final TextField field = new TextField();
        private final Label dirty = new Label("unsaved");
        private final HBox node;

        SettingRowState(Setting setting) {
            this.setting = setting;

            Label title = new Label(setting.title());
            title.getStyleClass().add("device-uid");
            title.setMinWidth(230);

            Label hint = new Label(setting.hint());
            hint.getStyleClass().add("device-meta");
            hint.setWrapText(true);
            hint.setMaxWidth(350);

            dirty.getStyleClass().addAll("badge", "badge-unpaired");
            dirty.setVisible(false);

            if (setting.hasOptions()) {
                combo.getItems().addAll(setting.options().keySet());
                combo.setOnAction(e -> onComboChanged());
            } else {
                field.setPromptText("Integer value");
                field.setOnAction(e -> commitField());
                field.focusedProperty().addListener((obs, lost, gained) -> {
                    if (lost) {
                        commitField();
                    }
                });
            }

            VBox titleBox = new VBox(2, title, hint);

            Region inputBox = new Region();
            HBox.setHgrow(inputBox, Priority.ALWAYS);
            node = new HBox(8, titleBox, inputBox,
                    setting.hasOptions() ? combo : field, dirty);
            node.setAlignment(Pos.CENTER_LEFT);
            node.setPadding(new Insets(2, 0, 2, 0));
            node.setMaxWidth(Double.MAX_VALUE);
        }

        HBox node() {
            return node;
        }

        private void onComboChanged() {
            String key = combo.getValue();
            if (key == null) {
                return;
            }
            Integer newVal = setting.options().get(key);
            if (newVal == null || newVal == setting.value()) {
                return;
            }
            markChange(newVal);
        }

        private void commitField() {
            String text = field.getText().trim();
            try {
                int parsed = Integer.parseInt(text);
                if (parsed != setting.value()) {
                    markChange(parsed);
                }
            } catch (NumberFormatException e) {
                // invalid input - revert to the model value
                field.setText(String.valueOf(setting.value()));
            }
        }

        /** Mirrors {@code initialValue ??= value} before assigning the new value. */
        private void markChange(int newVal) {
            if (setting.initialValue() == null) {
                setting.setInitialValue(setting.value());
            }
            setting.setValue(newVal);
            dirty.setVisible(true);
        }

        void refresh() {
            if (setting.hasOptions()) {
                String current = null;
                for (Map.Entry<String, Integer> entry : setting.options().entrySet()) {
                    if (entry.getValue() == setting.value()) {
                        current = entry.getKey();
                        break;
                    }
                }
                combo.setValue(current);
            } else {
                if (!field.getText().equals(String.valueOf(setting.value()))) {
                    field.setText(String.valueOf(setting.value()));
                }
            }
            dirty.setVisible(setting.modified());
        }
    }
}