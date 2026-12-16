import 'package:flutter/foundation.dart';

/// Shared Overview tile-grid edit-mode flag.
///
/// While editing, the grid's drag gestures must not compete with page
/// scrolling or TabBarView tab-swiping (on touch devices those win the
/// gesture arena and consume tile drags — on-device finding), so both
/// scroll physics are disabled for the duration. The OverviewScreen sets
/// this; MyHomePage listens and picks the TabBarView physics.
final ValueNotifier<bool> overviewEditing = ValueNotifier<bool>(false);
