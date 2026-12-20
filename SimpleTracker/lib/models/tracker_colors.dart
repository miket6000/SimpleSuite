import 'package:flutter/material.dart';

/// One swatch of the fixed tracker palette: a stable [id] (what the
/// registry persists — an id, never a raw hex, so the palette can be
/// tuned later without invalidating stored choices), a human-readable
/// [label] for the picker, and the [color] itself.
final class TrackerColorOption {
  final String id;
  final String label;
  final Color color;

  const TrackerColorOption(this.id, this.label, this.color);
}

/// The fixed palette a tracker colour is chosen from (the discovery
/// row's long-press menu → Set colour). The swatches are vivid enough
/// to read on both the dark app surfaces and satellite map imagery,
/// and distinct from the ground station's pin blue — blue is
/// deliberately absent from the palette so an assigned tracker never
/// looks like the ground station on the map.
abstract final class TrackerColors {
  /// The palette, in picker order.
  static const all = <TrackerColorOption>[
    TrackerColorOption('red', 'Red', Color(0xFFE53935)),
    TrackerColorOption('orange', 'Orange', Color(0xFFFB8C00)),
    TrackerColorOption('amber', 'Amber', Color(0xFFFFB300)),
    TrackerColorOption('yellow', 'Yellow', Color(0xFFFDD835)),
    TrackerColorOption('lime', 'Lime', Color(0xFF7CB342)),
    TrackerColorOption('green', 'Green', Color(0xFF43A047)),
    TrackerColorOption('teal', 'Teal', Color(0xFF00897B)),
    TrackerColorOption('cyan', 'Cyan', Color(0xFF00ACC1)),
    TrackerColorOption('purple', 'Purple', Color(0xFF8E24AA)),
    TrackerColorOption('pink', 'Pink', Color(0xFFD81B60)),
    TrackerColorOption('white', 'White', Color(0xFFECEFF1)),
  ];

  /// The colour an unassigned tracker renders with (the palette's Red —
  /// the chip, pin and jump button always show a colour, and picking
  /// Red must look exactly like the default).
  static const Color defaultColor = Color(0xFFE53935);

  /// The colour for a stored palette [id], or null when unassigned or
  /// unknown (an id from an older/newer palette stays on the record but
  /// renders as the default — red live pin, grey lost pins).
  static Color? byId(String? id) {
    if (id == null) return null;
    for (final option in all) {
      if (option.id == id) return option.color;
    }
    return null;
  }
}
