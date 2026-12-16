import 'dart:async';

import 'logging_service.dart';
import 'ground_station_service.dart';
import '../models/lora_config.dart';
import '../models/setting.dart';

/// Manages device settings: creates fresh instances, loads from the device
/// (§4.13 one-shot table) and uploads modified values (§4.14, applied
/// immediately — volatile in v2, caps bit 2 = 0). Also defines the channel
/// presets and option maps.
///
/// Port of SimpleTrackerJava `core/.../service/SettingsService.java`.
class V2SettingsService {
  static const int baseFrequencyHz = 434000000;
  static const int channelSpacingHz = 200000;

  static final List<ChannelPreset> channelPresets = _generateChannelPresets();

  static const Map<String, int> spreadingFactorOptions = {
    '5': 5, '6': 6, '7': 7, '8': 8,
    '9': 9, '10': 10, '11': 11, '12': 12,
  };

  static const Map<String, int> bandwidthOptions = {
    '7.8 kHz': 0x00, '10.4 kHz': 0x08, '15.6 kHz': 0x01,
    '20.8 kHz': 0x09, '31.25 kHz': 0x02, '41.7 kHz': 0x0a,
    '62.5 kHz': 0x03, '125 kHz': 0x04, '250 kHz': 0x05,
    '500 kHz': 0x06,
  };

  static const Map<String, int> codingRateOptions = {
    '4/5': 1, '4/6': 2, '4/7': 3, '4/8': 4,
  };

  static const Map<String, int> powerOptions = {
    '-9 dBm': -9, '-8 dBm': -8, '-7 dBm': -7,
    '-6 dBm': -6, '-5 dBm': -5, '-4 dBm': -4,
    '-3 dBm': -3, '-2 dBm': -2, '-1 dBm': -1,
    '0 dBm': 0, '1 dBm': 1, '2 dBm': 2,
    '3 dBm': 3, '4 dBm': 4, '5 dBm': 5,
    '6 dBm': 6, '7 dBm': 7, '8 dBm': 8,
    '9 dBm': 9, '10 dBm': 10, '11 dBm': 11,
    '12 dBm': 12, '13 dBm': 13, '14 dBm': 14,
    '15 dBm': 15, '16 dBm': 16, '17 dBm': 17,
    '18 dBm': 18, '19 dBm': 19, '20 dBm': 20,
    '21 dBm': 21, '22 dBm': 22,
  };

  static const Map<String, int> modeOptions = {
    'Tracker': 1,
    'Ground Station': 2,
  };

  final GroundStationService gs;
  final LoggingService log;
  final Map<String, Setting> _settings = _createDefaults();

  V2SettingsService(this.gs, this.log);

  Map<String, Setting> get settings => Map.unmodifiable(_settings);

  /// Load all settings from the connected device (§4.13: one-shot table).
  Future<void> loadFromDevice() async {
    final device = await gs.settingsGet();
    if (device == null) {
      await log.error('SETTINGS_GET failed');
      return;
    }
    if (device.isEmpty) {
      await log.info('Device settings table empty');
      return;
    }
    for (final entry in _settings.entries) {
      final value = device[entry.key];
      if (value != null) {
        entry.value.value = value;
      }
      // stamp the baseline for every setting (device value if present,
      // else the compiled default) so any user edit is uploaded
      entry.value.initialValue = entry.value.value;
    }
    await log.info('Loaded ${device.length} settings from device');
  }

  /// Upload all modified settings (§4.14; applies immediately, volatile).
  ///
  /// Returns true if all succeeded, false if any failed.
  Future<bool> uploadToDevice() async {
    var allOk = true;
    for (final entry in _settings.entries) {
      final setting = entry.value;
      if (setting.modified) {
        final ok = await gs.settingsSet(entry.key, setting.value);
        if (ok) {
          setting.initialValue = setting.value;
          await log.info(
              'Setting ${entry.key} updated to ${setting.value}');
        } else {
          await log.error('Device rejected setting ${entry.key}');
          allOk = false;
        }
      }
    }
    return allOk;
  }

  /// Apply a channel preset to the local settings model.
  void applyChannelPreset(ChannelPreset preset) {
    final f = _settings['f'];
    final s = _settings['s'];
    final b = _settings['b'];
    final c = _settings['c'];
    if (f != null) f.value = preset.config.frequencyHz;
    if (s != null) s.value = preset.config.spreadingFactor;
    if (b != null) b.value = preset.config.bandwidth;
    if (c != null) c.value = preset.codingRate;
  }

  static Map<String, Setting> _createDefaults() {
    final m = <String, Setting>{};
    m['f'] = Setting(
        commandChar: 'f',
        title: 'Frequency',
        value: 434000000,
        configurable: true,
        hint: 'The center frequency in Hz.');
    m['s'] = Setting(
        commandChar: 's',
        title: 'Spread Factor',
        value: 9,
        options: spreadingFactorOptions,
        configurable: true,
        hint: 'Length of chirp. Affects range and transmission time.');
    m['b'] = Setting(
        commandChar: 'b',
        title: 'Bandwidth',
        value: 4,
        options: bandwidthOptions,
        configurable: true,
        hint: 'Lower bandwidth increases range but reduces speed.');
    m['c'] = Setting(
        commandChar: 'c',
        title: 'Coding Rate',
        value: 1,
        options: codingRateOptions,
        configurable: true,
        hint: 'Ratio of data bits to transmitted bits.');
    m['d'] = Setting(
        commandChar: 'd',
        title: 'Transmit Power',
        value: 22,
        options: powerOptions,
        configurable: true,
        hint: 'Transmit power in dBm.');
    m['o'] = Setting(
        commandChar: 'o',
        title: 'Over-current',
        value: 150,
        configurable: true,
        hint: 'Over-current protection limit in mA.');
    m['p'] = Setting(
        commandChar: 'p',
        title: 'Preamble Length',
        value: 8,
        configurable: true,
        hint: 'Symbols used for synchronization.');
    m['m'] = Setting(
        commandChar: 'm',
        title: 'Mode',
        value: 2,
        options: modeOptions,
        configurable: true,
        hint: '1 = Tracker, 2 = Ground Station.');
    return m;
  }

  /// Channel label for a paired tracker, derived from the ground
  /// station's CURRENT settings at pair time: the firmware runs the PAIR
  /// flow against the current GS settings as the target channel
  /// (firmware v2proto.c V2_OP_SUBSCRIBE, AUTO_PAIR → start_pair(f, s, b)).
  /// The preset grid is matched by frequency only (SF/BW are not gated);
  /// an off-grid frequency labels the MHz value; a missing frequency
  /// returns null so the caller keeps the honest 'CH—' placeholder.
  static String? pairChannelLabel(Map<String, Setting> settings) {
    final f = settings['f'];
    if (f == null) return null;
    final freq = f.value;
    for (final preset in channelPresets) {
      if (preset.config.frequencyHz == freq) return 'CH${preset.number}';
    }
    return '${_formatMhz(freq)} MHz';
  }

  /// MHz with up to 3 decimals, trailing zeros trimmed ('434550000' Hz →
  /// '434.55'), matching the preset naming's precision.
  static String _formatMhz(int hz) {
    var s = (hz / 1000000.0).toStringAsFixed(3);
    while (s.endsWith('0')) {
      s = s.substring(0, s.length - 1);
    }
    if (s.endsWith('.')) s = s.substring(0, s.length - 1);
    return s;
  }

  static List<ChannelPreset> _generateChannelPresets() {
    final presets = <ChannelPreset>[];
    for (var i = 0; i < 25; i++) {
      final freq = baseFrequencyHz + channelSpacingHz * i;
      final name =
          'CH$i (${(freq / 1000000.0).toStringAsFixed(3)} MHz)';
      presets.add(ChannelPreset(
          i,
          name,
          LoraConfig(
              frequencyHz: freq, spreadingFactor: 10, bandwidth: 4),
          1));
    }
    return List.unmodifiable(presets);
  }
}
