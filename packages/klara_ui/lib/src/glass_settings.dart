import 'package:flutter/widgets.dart';

/// Global Liquid Glass controls. Every glass surface reads these, so
/// "Reduce Transparency" and opacity apply system-wide in one place.
@immutable
class GlassSettingsData {
  const GlassSettingsData({
    this.reduceTransparency = false,
    this.transparency = 1.0,
    this.dark = false,
  });

  /// Replace blur/translucency with solid fills (accessibility).
  final bool reduceTransparency;

  /// 0 = nearly opaque glass, 1 = full Liquid Glass.
  final double transparency;

  /// Dark glass appearance.
  final bool dark;

  GlassSettingsData copyWith({bool? reduceTransparency, double? transparency, bool? dark}) =>
      GlassSettingsData(
        reduceTransparency: reduceTransparency ?? this.reduceTransparency,
        transparency: transparency ?? this.transparency,
        dark: dark ?? this.dark,
      );

  @override
  bool operator ==(Object other) =>
      other is GlassSettingsData &&
      other.reduceTransparency == reduceTransparency &&
      other.transparency == transparency &&
      other.dark == dark;

  @override
  int get hashCode => Object.hash(reduceTransparency, transparency, dark);
}

class GlassSettings extends InheritedWidget {
  const GlassSettings({super.key, required this.data, required super.child});

  final GlassSettingsData data;

  static GlassSettingsData of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<GlassSettings>()?.data ??
      const GlassSettingsData();

  @override
  bool updateShouldNotify(GlassSettings oldWidget) => oldWidget.data != data;
}
