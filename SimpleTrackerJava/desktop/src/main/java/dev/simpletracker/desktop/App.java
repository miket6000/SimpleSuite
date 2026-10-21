package dev.simpletracker.desktop;

import dev.simpletracker.desktop.serial.JSerialCommTransport;
import dev.simpletracker.desktop.ui.MapView;
import dev.simpletracker.desktop.ui.OverviewView;
import dev.simpletracker.desktop.ui.SerialView;
import dev.simpletracker.desktop.ui.SettingsView;
import dev.simpletracker.desktop.ui.StatusBar;
import dev.simpletracker.desktop.ui.UiErrorLog;
import dev.simpletracker.state.TrackerProvider;
import javafx.application.Application;
import javafx.application.Platform;
import javafx.scene.Scene;
import javafx.scene.control.Tab;
import javafx.scene.control.TabPane;
import javafx.scene.layout.BorderPane;
import javafx.stage.Stage;

import java.nio.file.Path;
import java.util.concurrent.Executors;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.TimeUnit;

/** JavaFX desktop shell for the SimpleTracker ground station. */
public final class App extends Application {

    public static final int UI_REFRESH_MS = 1000;

    private TrackerProvider provider;
    private MapView mapView;
    private ScheduledExecutorService uiTimer;

    @Override
    public void start(Stage stage) {
        Thread.setDefaultUncaughtExceptionHandler((thread, error) ->
                UiErrorLog.record("Uncaught on " + thread.getName() + ": " + error, error));

        provider = TrackerProvider.create(new JSerialCommTransport());

        Path logDir = Path.of(System.getProperty("user.home"), ".simpletracker", "logs");
        provider.start(logDir);

        StatusBar statusBar = new StatusBar(provider);
        mapView = new MapView(provider);
        TabPane tabs = new TabPane();
        tabs.setTabClosingPolicy(TabPane.TabClosingPolicy.UNAVAILABLE);
        tabs.getTabs().addAll(
                new Tab("Overview", new OverviewView(provider)),
                new Tab("Map", mapView),
                new Tab("Settings", new SettingsView(provider)),
                new Tab("Serial Connection", new SerialView(provider)));

        // Guaranteed 1 Hz map refresh regardless of provider event cadence.
        uiTimer = Executors.newSingleThreadScheduledExecutor(r -> {
            Thread t = new Thread(r, "ui-refresh");
            t.setDaemon(true);
            return t;
        });
        uiTimer.scheduleAtFixedRate(() -> {
            try {
                mapView.tick();
            } catch (Throwable error) {
                UiErrorLog.record("uiTimer tick failed", error);
            }
        }, 1, UI_REFRESH_MS, TimeUnit.MILLISECONDS);

        BorderPane root = new BorderPane();
        root.getStyleClass().add("app-root");
        root.setTop(statusBar);
        root.setCenter(tabs);

        Scene scene = new Scene(root, 1280, 860);
        scene.getStylesheets().add(
                App.class.getResource("/dev/simpletracker/desktop/simpletracker.css").toExternalForm());

        stage.setTitle("SimpleTracker Ground Station");
        stage.setScene(scene);
        stage.setOnCloseRequest(event -> {
            if (uiTimer != null) {
                uiTimer.shutdownNow();
            }
            provider.dispose();
            Platform.exit();
        });
        stage.show();
    }

    public static void main(String[] args) {
        launch(args);
    }
}