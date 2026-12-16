# On-device widget-tree debugging (Wi-Fi/Tailscale adb)

Flutter's debug tools (widget/render tree with sizes) work over wireless
adb — no USB needed:

1. Install a DEBUG or PROFILE build (release builds have no VM service):
   `flutter build apk --debug --split-per-abi` (or `--profile`)
2. Launch the app, then grab the VM service address from logcat:
   `adb -s <device> logcat -d | grep "Dart VM Service"`
   → `http://127.0.0.1:<port>/<token>/`
3. Forward it: `adb -s <device> forward tcp:<port> tcp:<port>`
4. Dump the widget tree (or `ext.flutter.debugDumpRenderTree` for sizes):
   `dart utils/vmservice_call.dart "ws://127.0.0.1:<port>/<token>/ws" \
        ext.flutter.debugDumpApp`
   The full tree prints in the RESPONSE; render trees include every box's
   `size:`. Also works for `ext.flutter.debugDumpRenderTree`,
   `ext.flutter.debugDumpSemantics`, etc.

Note: the VM service port re-randomizes per app launch; the auth token
changes too — re-read both from logcat after each restart.
