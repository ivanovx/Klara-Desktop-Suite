import 'package:flutter/widgets.dart';

/// Resolves freedesktop icon names (e.g. `utilities-terminal`) to images.
///
/// Phase 1 ships a subset of Papirus as Flutter assets. On Klara proper this
/// becomes a lookup in `/usr/share/icons/<theme>/<size>/apps/<name>.svg`
/// following the freedesktop icon theme spec.
@immutable
class KlaraIconThemeData {
  const KlaraIconThemeData({this.assetDir = 'assets/icons'});

  final String assetDir;

  String assetFor(String iconName) => '$assetDir/$iconName.svg';
}

class KlaraIconTheme extends InheritedWidget {
  const KlaraIconTheme({super.key, required this.data, required super.child});

  final KlaraIconThemeData data;

  static KlaraIconThemeData of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<KlaraIconTheme>()?.data ??
      const KlaraIconThemeData();

  @override
  bool updateShouldNotify(KlaraIconTheme oldWidget) => oldWidget.data.assetDir != data.assetDir;
}
