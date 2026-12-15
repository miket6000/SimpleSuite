#!/usr/bin/env bash
# Install the Android SDK pieces required to build the SimpleTracker
# Flutter app (compileSdk/targetSdk 36, minSdk 24, NDK 28.2.13676358 —
# the versions pinned by Flutter 3.50.3's gradle plugin).
#
# Usage:  sudo ./install-android-sdk.sh [SDK_ROOT]
#         (default SDK_ROOT=/opt/android-sdk, where cmdline-tools already live)
#
# Idempotent: re-running only fetches what is missing.
set -euo pipefail

# Never fail silently: report the failing line on any error exit.
trap 'echo "ERROR: install script failed at line $LINENO (exit $?)" >&2' ERR

SDK_ROOT="${1:-/opt/android-sdk}"

if [[ $EUID -ne 0 ]]; then
  echo "This script must run as root (sudo) — it writes into $SDK_ROOT." >&2
  exit 1
fi

# --- locate a JDK (sdkmanager needs Java 17+) -------------------------------
find_jdk() {
  # 1. an explicit JAVA_HOME always wins
  if [[ -n "${JAVA_HOME:-}" && -x "$JAVA_HOME/bin/java" ]]; then
    echo "$JAVA_HOME"; return 0
  fi
  # 2. the system OpenJDK (highest java-*-openjdk-* under /usr/lib/jvm)
  local jdk
  jdk="$(ls -d /usr/lib/jvm/java-*-openjdk-* 2>/dev/null | sort -V | tail -n 1 || true)"
  if [[ -n "$jdk" && -x "$jdk/bin/java" ]]; then
    echo "$jdk"; return 0
  fi
  # 3. any other system JVM
  jdk="$(ls -d /usr/lib/jvm/* 2>/dev/null | grep -v java-[0-9] | tail -n 1 || true)"
  if [[ -n "$jdk" && -x "$jdk/bin/java" ]]; then
    echo "$jdk"; return 0
  fi
  # 4. last resort: the tmpfs JDK used for the Java app work on this box
  #    (NOTE: /tmp is tmpfs — this disappears on reboot; prefer 1/2)
  if [[ -x /tmp/opencode/jdk-21.0.13.1+2/bin/java ]]; then
    echo "/tmp/opencode/jdk-21.0.13.1+2 (WARNING: tmpfs copy)" >&2
    echo "/tmp/opencode/jdk-21.0.13.1+2"; return 0
  fi
  return 1
}

if ! JAVA_HOME="$(find_jdk)"; then
  cat >&2 <<'EOF'
No JDK found for sdkmanager. Install one first, e.g.:
    sudo apt-get install -y openjdk-21-jdk-headless
or extract a JDK 21 tarball somewhere durable (note: /tmp/opencode/... is
tmpfs and disappears on reboot), then re-run with JAVA_HOME=<path>.
EOF
  exit 1
fi
export JAVA_HOME
echo "Using JDK: $JAVA_HOME"

SDKMANAGER="$(command -v sdkmanager || echo "$SDK_ROOT/cmdline-tools/latest/bin/sdkmanager")"
if [[ ! -x "$SDKMANAGER" ]]; then
  echo "sdkmanager not found. Install the Android commandline-tools first," >&2
  echo "e.g. unzip them to $SDK_ROOT/cmdline-tools/latest and re-run." >&2
  exit 1
fi
echo "Using sdkmanager: $SDKMANAGER"

# --- accept licenses (writes $SDK_ROOT/licenses) -----------------------------
# NOTE: `yes | sdkmanager` makes `yes` exit 141 (SIGPIPE) once sdkmanager
# finishes. Under `set -o pipefail` that kills the script with no message
# (the original silent failure). The pipeline status WITHOUT pipefail is
# sdkmanager's own exit code, which is what we actually want.
accept_licenses() {
  set +o pipefail
  yes | "$SDKMANAGER" --sdk_root="$SDK_ROOT" --licenses >/dev/null
  local st=$?
  set -o pipefail
  return $st
}
echo "Accepting Android SDK licenses..."
accept_licenses || {
  echo "ERROR: license acceptance failed (sdkmanager exit $?)" >&2
  exit 1
}

# --- install the packages this project needs ----------------------------------
# - cmdline-tools;latest   -> flutter doctor requires the 'latest' layout
#                             (the bare '9.0' dir alone triggers a warning)
# - platform-tools         -> adb (also used for the bench/on-device runs)
# - platforms;android-36   -> compileSdk/targetSdk 36
# - build-tools 36.x       -> AGP picks its preferred one; install both stables
# - ndk;28.2.13676358      -> pinned by flutter.ndkVersion (Flutter 3.50.3)
PACKAGES=(
  "cmdline-tools;latest"
  "platform-tools"
  "platforms;android-36"
  "platforms;android-35"   # transitively required by package:jni plugins
  "build-tools;36.0.0"
  "build-tools;36.1.0"
  "ndk;28.2.13676358"
)

echo "Installing SDK packages into $SDK_ROOT ..."
"$SDKMANAGER" --sdk_root="$SDK_ROOT" "${PACKAGES[@]}"

# --- verify --------------------------------------------------------------------
echo
echo "Installed components:"
"$SDKMANAGER" --sdk_root="$SDK_ROOT" --list_installed 2>/dev/null || true
echo
cat <<EOF
Done. Next steps (as your normal user, not sudo):

  export ANDROID_HOME=$SDK_ROOT          # or: flutter config --android-sdk $SDK_ROOT
  flutter doctor                          # should show the Android toolchain green
  flutter build apk --debug               # from the SimpleTracker/ directory
EOF
