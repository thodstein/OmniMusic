import 'package:material_ui/material_ui.dart';

import '../core/omni_tokens.dart';

/// Layout density contract for the adaptive shell.
///
/// The desktop shell wraps its subtree in an [OmniDensity] driven by
/// `AppSettings.compactDesktop`; widgets read [OmniDensity.isCompact] to shrink
/// sidebar width / top bar height / row heights without touching the responsive
/// breakpoints or the mobile layout.
class OmniDensity extends InheritedWidget {
  const OmniDensity({super.key, required this.compact, required super.child});

  /// Reduced spacing for dense desktop workspaces.
  final bool compact;

  /// Compact sidebar width (vs [OmniSizes.sidebarWidth]).
  static const double compactSidebarWidth = 208;

  /// Compact desktop top bar height (vs [topBarHeight]).
  static const double compactTopBarHeight = 48;

  /// Regular desktop top bar height.
  static const double topBarHeight = 60;

  static bool isCompact(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<OmniDensity>()?.compact ??
      false;

  static double sidebarWidth(BuildContext context) =>
      isCompact(context) ? compactSidebarWidth : OmniSizes.sidebarWidth;

  static double topBarHeightFor(BuildContext context) =>
      isCompact(context) ? compactTopBarHeight : topBarHeight;

  @override
  bool updateShouldNotify(OmniDensity oldWidget) =>
      oldWidget.compact != compact;
}
