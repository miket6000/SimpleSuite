import '../providers/tracker_provider.dart';
import '../services/settings_service.dart' show V2SettingsService;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../widgets/setting_row.dart';

final GlobalKey<SettingPageState> settingPageKey =
    GlobalKey<SettingPageState>();

class SettingPage extends StatefulWidget {
  const SettingPage({super.key});
  @override
  State<SettingPage> createState() => SettingPageState();
}

class SettingPageState extends State<SettingPage> {
  int? selectedChannelIndex;
  bool _isUploading = false;
  String? _status;

  Future<void> updateSettings() async {
    final provider = Provider.of<TrackerProvider>(context, listen: false);
    final messenger = ScaffoldMessenger.of(context);
    setState(() {
      _isUploading = true;
      _status = 'Uploading…';
    });

    try {
      final ok = await provider.uploadSettings();
      if (!mounted) return;
      final msg = ok ? 'Settings uploaded.' : 'Some settings failed — check the terminal log.';
      setState(() => _status = msg);
      messenger.showSnackBar(
        SnackBar(content: Text(msg)),
      );
    } finally {
      if (mounted) setState(() => _isUploading = false);
    }
  }

  // V2: factory reset is not supported (settings are volatile, caps bit 2
  // is off) — Java parity keeps the button permanently disabled with the
  // explanation rendered below it.

  @override
  Widget build(BuildContext context) {
    final provider = Provider.of<TrackerProvider>(context);
    final deviceSettings = provider.settings;

    final settingRows = deviceSettings.entries
        .map((entry) => SettingRow(
              setting: entry.value,
              onChanged: (newVal) {
                entry.value.initialValue ??= entry.value.value;
                setState(() {
                  if (newVal != null) entry.value.value = newVal;
                });
              },
            ))
        .toList();

    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: 800),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: ListView(
            children: [
              // Java SettingsView parity: preset combo overwrites the
              // f/s/b/c rows locally — the Upload Settings button sends
              // them to the device.
              DropdownButton<int>(
                value: selectedChannelIndex,
                hint: const Text("Select Channel"),
                items: V2SettingsService.channelPresets.map((channel) {
                  return DropdownMenuItem<int>(
                    value: channel.number,
                    child: Text(channel.name),
                  );
                }).toList(),
                onChanged: provider.isConnected
                    ? (index) {
                        final channel = V2SettingsService.channelPresets
                            .firstWhere((c) => c.number == index);
                        setState(() {
                          selectedChannelIndex = index;
                          provider.applyChannelPreset(channel);
                          _status =
                              'Preset ${channel.name} applied to the '
                              'frequency/spread/bandwidth/coding rows — '
                              'press Upload to send.';
                        });
                      }
                    : null,
              ),
              const Padding(
                padding: EdgeInsets.only(bottom: 8),
                child: Text(
                  'Presets overwrite the frequency, spreading factor, '
                  'bandwidth and coding-rate rows locally; upload them '
                  'with the button below.',
                  style: TextStyle(fontSize: 12, color: Colors.white54),
                ),
              ),
              ...settingRows,
              if (_status != null)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(_status!,
                      style: const TextStyle(fontSize: 13)),
                ),
              Flex(
                direction: Axis.horizontal,
                mainAxisAlignment: MainAxisAlignment.spaceAround,
                children: [
                  // Java parity: factory reset is disabled in v2 (the
                  // button is dead — settings are volatile, caps bit 2 off)
                  ElevatedButton(
                    onPressed: null,
                    child: const Text("Factory Reset"),
                  ),
                  ElevatedButton(
                    // Java disables Upload when disconnected or uploading
                    onPressed: (provider.isConnected && !_isUploading)
                        ? () => updateSettings()
                        : null,
                    child: _isUploading
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2))
                        : const Text("Upload Settings"),
                  ),
                ],
              ),
              // keep the v2 explanation accessible (Java status text parity)
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: Text(
                  'Factory reset is not supported in v2 (settings are '
                  'volatile).',
                  style: TextStyle(fontSize: 12, color: Colors.white38),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
