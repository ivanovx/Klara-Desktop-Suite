import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_svg/flutter_svg.dart';

import 'icon_theme.dart';

/// An application icon from the active icon theme, rendered as a vector so
/// it stays sharp at any Dock magnification.
class AppIcon extends StatelessWidget {
  const AppIcon({super.key, required this.iconName, required this.size});

  final String iconName;
  final double size;

  /// Shown for apps whose icon the theme does not have.
  static const fallback = 'application-x-executable';

  @override
  Widget build(BuildContext context) {
    final theme = KlaraIconTheme.of(context);
    return SvgPicture(
      _IconLoader(theme.assetFor(iconName), theme.assetFor(fallback)),
      width: size,
      height: size,
      fit: BoxFit.contain,
      placeholderBuilder: (_) => SizedBox.square(dimension: size),
    );
  }
}

/// Loads [fallbackName] when the theme has no [assetName], and draws nothing
/// when it has neither. Doing it here
/// rather than in an `errorBuilder` keeps a missing icon from being reported
/// as an unhandled exception.
class _IconLoader extends SvgAssetLoader {
  const _IconLoader(super.assetName, this.fallbackName);

  final String fallbackName;

  static const _blank = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1 1"/>';

  @override
  Future<ByteData?> prepareMessage(BuildContext? context) async {
    final bundle = context == null ? rootBundle : DefaultAssetBundle.of(context);
    for (final name in [assetName, fallbackName]) {
      try {
        return await bundle.load(name);
      } on FlutterError {
        continue; // not in the bundle
      }
    }
    return ByteData.sublistView(utf8.encode(_blank));
  }
}
