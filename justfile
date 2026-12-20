# SimpleSuite monorepo recipes
# Subprojects: SimpleTrackerJava (JavaFX desktop, Gradle),
#              SimpleTracker (Flutter, Android + Linux desktop),
#              SimpleTrackerLogAnalyzer (Python log -> KML/CSV tool)

set shell := ["bash", "-cu"]

default:
    @just --list

# ---------- everything ----------

# Build all subprojects
build: java-build flutter-build

# Run all test suites
test: java-test flutter-test analyzer-test

# Clean all build artifacts
clean: java-clean flutter-clean analyzer-clean

# ---------- SimpleTrackerJava (Gradle) ----------

# Build the Java app (core + desktop jars/install)
java-build:
    cd SimpleTrackerJava && ./gradlew :desktop:installDist

# Run Java unit tests
java-test:
    cd SimpleTrackerJava && ./gradlew test

# Run the JavaFX desktop app
java-run:
    cd SimpleTrackerJava && ./gradlew :desktop:run

# Build a self-contained Linux app image via jpackage
java-image:
    cd SimpleTrackerJava && ./gradlew :desktop:jpackageImage

java-clean:
    cd SimpleTrackerJava && ./gradlew clean

# ---------- SimpleTracker (Flutter) ----------

# Build the Flutter Linux desktop app
flutter-build target="linux":
    cd SimpleTracker && flutter build {{target}}

# Run Flutter unit tests
flutter-test:
    cd SimpleTracker && flutter test

# Static analysis of the Flutter app
flutter-analyze:
    cd SimpleTracker && flutter analyze

# Run the Flutter app (target: linux by default)
flutter-run target="linux":
    cd SimpleTracker && flutter run -d {{target}}

flutter-clean:
    cd SimpleTracker && flutter clean

# ---------- SimpleTrackerLogAnalyzer (Python) ----------

# Create/refresh the analyzer virtualenv (deps from requirements.txt)
analyzer-venv:
    cd SimpleTrackerLogAnalyzer && python3 -m venv venv \
        && ./venv/bin/pip install --upgrade pip \
        && ./venv/bin/pip install -r requirements.txt

# Run the analyzer's unit tests
analyzer-test:
    cd SimpleTrackerLogAnalyzer && ./venv/bin/python -m pytest tests/

# Convert a serial log to KML: just analyzer LOG.txt OUT.kml [extra args...]
analyzer log out *args:
    cd SimpleTrackerLogAnalyzer && ./venv/bin/python main.py {{log}} {{out}} {{args}}

analyzer-clean:
    rm -rf SimpleTrackerLogAnalyzer/venv SimpleTrackerLogAnalyzer/output/*
