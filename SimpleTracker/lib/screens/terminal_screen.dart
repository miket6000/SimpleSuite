import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../providers/tracker_provider.dart';
import '../widgets/serial_display.dart';

class TerminalScreen extends StatefulWidget {
  const TerminalScreen({super.key});

  @override
  TerminalScreenState createState() => TerminalScreenState();
}

class TerminalScreenState extends State<TerminalScreen> {
  /// Ring-buffer entries hidden by the on-screen Clear (Java SerialView
  /// parity: Clear clears only the display, not the log file or the ring
  /// buffer). Tracked as an index into the ring, adjusted when the ring
  /// drops old entries from its front so it never drifts past the buffer.
  int? _clearedAtIndex;
  int _prevLogLength = 0;

  List<String> _visibleLogs(List<String> logs) {
    // the ring buffer drops old entries from the front; if it shrank since
    // the last build, the hidden window shrank with it (G4 note 8)
    if (logs.length < _prevLogLength && _clearedAtIndex != null) {
      _clearedAtIndex = _clearedAtIndex! - (_prevLogLength - logs.length);
      if (_clearedAtIndex! <= 0) _clearedAtIndex = null;
    }
    _prevLogLength = logs.length;
    final cut = _clearedAtIndex;
    if (cut == null) return logs;
    if (cut >= logs.length) return const [];
    return logs.sublist(cut);
  }

  @override
  Widget build(BuildContext context) {
    final provider = Provider.of<TrackerProvider>(context);
    final logFile = provider.logFilePath;

    // Ensure dropdown value is only used when present exactly once
    final ports = provider.availablePorts.toList();
    final uniquePorts = <String>[];
    final seen = <String>{};
    for (var p in ports) {
      if (seen.add(p)) uniquePorts.add(p);
    }
    final safeSelected = (provider.selectedPort != null &&
            uniquePorts.contains(provider.selectedPort))
        ? provider.selectedPort
        : null;

    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        children: [
          // Desktop only: manual port selection. On Android the provider
          // auto-connects to the attached tracker, so this row is hidden
          // and the screen is a pure log terminal.
          if (!Platform.isAndroid)
            Row(children: [
              Expanded(
                child: DropdownButton<String>(
                  hint: const Text("Select Port"),
                  value: safeSelected,
                  isExpanded: true,
                  items: uniquePorts
                      .map((p) => DropdownMenuItem(value: p, child: Text(p)))
                      .toList(),
                  onChanged: (value) {
                    provider.selectPort(value);
                  },
                ),
              ),
              const SizedBox(width: 16),
              ElevatedButton(
                onPressed: provider.isConnected
                    ? provider.disconnect
                    : provider.connect,
                child: Text(
                    provider.isConnected ? "Disconnect" : "Connect"),
              )
            ]),
          SizedBox(height: 16),
          Expanded(
            child: SerialDisplay(logs: _visibleLogs(provider.logs)),
          ),
          SizedBox(height: 16),
          Row(children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SelectableText(
                    (logFile != null)
                        ? "See logfile at $logFile"
                        : "Initializing log",
                  ),
                  // The paired CSV recorder (fixes + RSSI for plotting).
                  if (provider.flightLogPath != null)
                    SelectableText("Flight log: ${provider.flightLogPath}"),
                ],
              ),
            ),
            TextButton(
              onPressed: () => setState(() => _clearedAtIndex = provider.logs.length),
              child: const Text('Clear'),
            ),
          ],),
        ],
      ),
    );
  }
}
