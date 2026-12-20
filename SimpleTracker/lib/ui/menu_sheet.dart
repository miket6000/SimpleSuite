import 'package:flutter/material.dart';

/// One row of a [showMenuSheet]: [value] is returned when the row is
/// tapped. A row is rendered EITHER as an action (icon + [label]) or as
/// a choice ([selected] non-null → radio rendering); [trailing] is
/// optional dim text (e.g. the unit symbol).
final class MenuSheetItem<T> {
  final T value;
  final String label;

  /// Leading icon for an action row (ignored when [selected] is set).
  final IconData? icon;

  /// Choice-row rendering: true = ticked radio, false = unticked radio.
  /// Null → this row is an action row and shows [icon] instead.
  final bool? selected;

  /// Optional dim trailing text (e.g. the unit symbol).
  final String? trailing;

  /// Leading colour square (a palette swatch, e.g. the tracker colour
  /// picker). Shown next to the radio on a choice row, instead of the
  /// icon on an action row.
  final Color? swatch;

  const MenuSheetItem(
    this.value,
    this.label, {
    this.icon,
    this.selected,
    this.trailing,
    this.swatch,
  });
}

/// The app's long-press menu: a modal bottom sheet with a
/// `<subject> — <kind>` title and one row per option. Shared by the
/// Overview tile unit chooser and the tracker-row actions so the two
/// long-press menus stay consistent (user preference: the sheet, not a
/// position popup).
Future<T?> showMenuSheet<T>({
  required BuildContext context,
  required String title,
  required List<MenuSheetItem<T>> items,
}) {
  return showModalBottomSheet<T>(
    context: context,
    builder: (sheet) => SafeArea(
      // Scrollable so a long menu (e.g. the colour palette) cannot
      // overflow the sheet's height cap on a small screen.
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Text(title, style: Theme.of(sheet).textTheme.titleMedium),
            ),
            for (final item in items)
              ListTile(
                leading: item.selected == null && item.swatch == null
                    ? Icon(item.icon)
                    : Row(mainAxisSize: MainAxisSize.min, children: [
                        if (item.selected != null)
                          Icon(item.selected!
                              ? Icons.radio_button_checked
                              : Icons.radio_button_off),
                        if (item.swatch != null) ...[
                          const SizedBox(width: 8),
                          Container(
                            width: 18,
                            height: 18,
                            decoration: BoxDecoration(
                              color: item.swatch,
                              borderRadius: BorderRadius.circular(4),
                            ),
                          ),
                        ],
                      ]),
                title: Text(item.label),
                trailing: item.trailing != null
                    ? Text(item.trailing!,
                        style: Theme.of(sheet)
                            .textTheme
                            .bodyMedium
                            ?.copyWith(color: Colors.white60))
                    : null,
                onTap: () => Navigator.pop(sheet, item.value),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    ),
  );
}
