import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'screens/overview_screen.dart';
import 'screens/map_screen.dart';
import 'package:provider/provider.dart';
import 'providers/tracker_provider.dart';
import 'ui/edit_mode.dart';
import 'screens/settings_screen.dart';
import 'screens/terminal_screen.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  if (Platform.isAndroid) {
    // Full screen: the tracker UI is dense and already uses the full
    // display, so hide the system status bar and navigation buttons
    // (sticky immersive — a swipe reveals them temporarily).
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  }
  runApp(
    ChangeNotifierProvider(
      create: (_) => TrackerProvider(),
      child: const SimpleTrackerApp(),
    ),
  );
}

class SimpleTrackerApp extends StatelessWidget {
  /// Test seam: inject a provider with a scripted transport; null builds
  /// the real one (real serial transports on the host device).
  final TrackerProvider? provider;

  const SimpleTrackerApp({super.key, this.provider});

  @override
  Widget build(BuildContext context) {
    // Only inject the provider when a test supplied one. When null, main()
    // already created the single real provider above — creating another
    // here would start a second port scanner / GroundStation.
    final app = MaterialApp(
      title: 'SimpleTracker',
      theme: ThemeData.dark(),
      debugShowCheckedModeBanner: false,
      home: DefaultTabController(
        length: 4, // Overview | Map | Settings | Serial (channel scan removed for V2, D1)
        child: MyHomePage(),
      ),
    );
    if (provider == null) return app;
    return ChangeNotifierProvider<TrackerProvider>.value(
      value: provider!,
      child: app,
    );
  }
}


class MyHomePage extends StatefulWidget {
  const MyHomePage({super.key});

  @override
  MyHomePageState createState() => MyHomePageState();
}

class MyHomePageState extends State<MyHomePage> {
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      // No AppBar: the title bar is removed to free screen estate (field
      // ergonomics). Navigation lives in a bottom TabBar — the same strip
      // the removed status bar used to occupy, so no net estate loss.
      //
      // While the Overview tile grid is in edit mode, tab-swiping is
      // disabled: its horizontal drag recognizer competes with the tile
      // drags in the gesture arena and consumes them (on-device finding).
      // Tapping tabs still switches.
      body: ValueListenableBuilder<bool>(
        valueListenable: overviewEditing,
        builder: (context, editing, _) => TabBarView(
          physics: editing ? const NeverScrollableScrollPhysics() : null,
          children: [
            OverviewScreen(),
            MapScreen(),
            SettingPage(),
            TerminalScreen(),
          ],
        ),
      ),
      bottomNavigationBar: TabBar(
        tabs: [
          Tab(icon: Icon(Icons.home), text: "Overview"),
          Tab(icon: Icon(Icons.map), text: "Map"),
          // Channel scan removed for V2 (D1): the Overview discovery
          // scan replaces it (Java reference parity).
          Tab(icon: Icon(Icons.settings), text: "Settings"),
          Tab(icon: Icon(Icons.text_fields_rounded), text: "Serial"),
        ],
      ),
    );
  }
}
