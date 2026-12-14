import 'lora_config.dart';

/// A single device setting that can be read/written over serial (V2 §8).
/// Port of SimpleTrackerJava `core/.../model/Setting.java`.
class Setting {
  final String commandChar;
  final String title;
  final String hint;
  final bool configurable;
  final Map<String, int>? options;
  int value;
  int? initialValue;

  Setting({
    required this.commandChar,
    required this.title,
    required this.value,
    this.initialValue,
    this.options,
    required this.configurable,
    required this.hint,
  });

  bool get hasOptions => options != null;

  /// True once the device table has stamped a baseline and the value
  /// differs from it (only modified rows are uploaded, §4.14).
  bool get modified => initialValue != null && value != initialValue;

  @override
  String toString() => '$title ($commandChar): $value';
}

/// A named channel preset. Channel 0 is the discovery channel
/// (434.000 MHz); channels 1-24 are spaced 200 kHz apart.
/// Port of SimpleTrackerJava `core/.../model/ChannelPreset.java`.
class ChannelPreset {
  final int number;
  final String name;
  final LoraConfig config;
  final int codingRate;

  const ChannelPreset(this.number, this.name, this.config, this.codingRate);

  @override
  String toString() => name;
}
