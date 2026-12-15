package com.example.gps_tracker

import android.os.Bundle
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import io.flutter.embedding.android.FlutterActivity

/// Immersive fullscreen: the tracker UI is dense and already uses the
/// full display, so the system status bar and navigation buttons are
/// hidden. Applied natively (not just via SystemChrome in Dart) because
/// the activity re-applies its own system UI after launch and some OEM
/// skins (One UI) ignore the Flutter-side call alone. Swiping reveals
/// the bars transiently (BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE).
class MainActivity : FlutterActivity() {
    private fun applyImmersive() {
        val controller =
            WindowInsetsControllerCompat(window, window.decorView)
        controller.hide(WindowInsetsCompat.Type.systemBars())
        controller.systemBarsBehavior =
            WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // content draws edge to edge (under the hidden bars)
        WindowCompat.setDecorFitsSystemWindows(window, false)
        applyImmersive()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) applyImmersive()
    }
}
