import 'package:flutter/widgets.dart';
import 'package:flutter_svg/flutter_svg.dart';

import 'icon_theme.dart';

/// An application icon from the active icon theme, rendered as a vector so
/// it stays sharp at any Dock magnification.
class AppIcon extends StatelessWidget {
  const AppIcon({super.key, required this.iconName, required this.size});

  final String iconName;
  final double size;

  @override
  Widget build(BuildContext context) {
    final theme = KlaraIconTheme.of(context);
    return SvgPicture.asset(
      theme.assetFor(iconName),
      width: size,
      height: size,
      fit: BoxFit.contain,
      placeholderBuilder: (_) => SizedBox.square(dimension: size),
    );
  }
}
