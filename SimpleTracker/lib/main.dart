import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'screens/overview_screen.dart';
import 'screens/map_screen.dart';
import 'package:provider/provider.dart';
import 'providers/tracker_provider.dart';
import 'screens/settings_screen.dart';
import 'screens/terminal_screen.dart';
import 'widgets/status_bar.dart';

void main() {
  if (Platform.isAndroid) {
    // Full screen: the tracker UI is dense and already uses the full
    // display, so hide the system status bar and navigation buttons
    // (sticky immersive — a swipe reveals them temporarily).
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  }
  runApp(
    ChangeNotifierProvider(
      create: (_) => TrackerProvider(),
      child: SimpleTrackerApp(),
    ),
  );
}

class SimpleTrackerApp extends StatelessWidget {
  const SimpleTrackerApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'SimpleTracker',
      theme: ThemeData.dark(),
      debugShowCheckedModeBanner: false,
      home: DefaultTabController(
        length: 4, // Overview | Map | Settings | Serial (channel scan removed for V2, D1)
        child: MyHomePage(),
      ),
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
    final provider = Provider.of<TrackerProvider>(context);
    return Scaffold(
      appBar: AppBar(
        title: Text('SimpleTracker'),
        bottom: TabBar(
          tabs: [
            Tab(icon: Icon(Icons.home), text: "Overview"),
            Tab(icon: Icon(Icons.map), text: "Map"),
            // Channel scan removed for V2 (D1): the Overview discovery
            // scan replaces it (Java reference parity).
            Tab(icon: Icon(Icons.settings), text: "Settings"),
            Tab(icon: Icon(Icons.text_fields_rounded), text: "Serial Connection"),
          ],
        ),
      ),
      body: TabBarView(
        children: [
          OverviewScreen(),
          MapScreen(),
          SettingPage(),
          TerminalScreen(),
        ],
      ),
      bottomNavigationBar: StatusBar(
        isGpsFix: provider.remotePacketHasFix && provider.isConnected && provider.isRemoteOnline,
        isTrackerOnline: provider.isRemoteOnline && provider.isConnected,
        isLocalGPSFix: provider.telemetry?.localFix?.hasFix ?? false,
        isConnected: provider.isConnected,
      ),
    );
  }
}
