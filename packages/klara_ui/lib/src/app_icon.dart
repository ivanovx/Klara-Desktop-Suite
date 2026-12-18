import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_svg/flutter_svg.dart';

import 'icon_theme.dart';

/// An icon from the active icon theme (bundled vectors first, then the
/// system themes), sharp at any Dock magnification.
class AppIcon extends StatelessWidget {
  const AppIcon({super.key, required this.iconName, required this.size, this.fallback = 'application-x-executable'});

  final String iconName;
  final double size;

  /// Used when [iconName] exists nowhere.
  final String fallback;

  @override
  Widget build(BuildContext context) {
    final theme = KlaraIconTheme.of(context);
    final lookup = IconLookup.instance;
    final src = lookup.resolve(iconName, theme.assetDir) ?? lookup.resolve(fallback, theme.assetDir);
    final placeholder = SizedBox.square(dimension: size);
    return switch (src) {
      IconAsset(:final asset) => SvgPicture.asset(
          asset,
          width: size,
          height: size,
          fit: BoxFit.contain,
          placeholderBuilder: (_) => placeholder,
        ),
      IconFile(:final path, :final isSvg) when isSvg => SvgPicture.file(
          File(path),
          width: size,
          height: size,
          fit: BoxFit.contain,
          placeholderBuilder: (_) => placeholder,
        ),
      IconFile(:final path) => Image.file(
          File(path),
          width: size,
          height: size,
          fit: BoxFit.contain,
          filterQuality: FilterQuality.medium,
          errorBuilder: (c, e, s) => placeholder,
        ),
      null => placeholder,
    };
  }
}
