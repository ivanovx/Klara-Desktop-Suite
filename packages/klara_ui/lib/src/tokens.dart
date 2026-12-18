import 'package:flutter/widgets.dart';

/// Design tokens shared by every Klara surface.
abstract final class KlaraTokens {
  /// Height of the Pane (top menu bar).
  static const double paneHeight = 30;

  /// Accent used for menu highlight, selection etc.
  static const Color accent = Color(0xFF0A84FF);

  /// Concentric corners: an inner radius plus the padding between the
  /// inner and outer shape gives the outer radius.
  static double concentric(double innerRadius, double padding) => innerRadius + padding;

  static const double menuRadius = 12;
  static const double menuItemRadius = 6;
  static const double menuItemHeight = 24;

  static const Duration fast = Duration(milliseconds: 140);
  static const Duration medium = Duration(milliseconds: 240);

  /// Base UI text. Used as a full DefaultTextStyle (not merged) so overlay
  /// layers never inherit Flutter's red "missing Material" fallback style.
  static const TextStyle text = TextStyle(
    fontSize: 13.5,
    fontWeight: FontWeight.w400,
    color: Color(0xE0000000),
    decoration: TextDecoration.none,
    letterSpacing: -0.1,
    height: 1.2,
  );

  static const List<Shadow> textOnWallpaperShadow = [
    Shadow(color: Color(0x40000000), blurRadius: 6, offset: Offset(0, 0.5)),
  ];
}
