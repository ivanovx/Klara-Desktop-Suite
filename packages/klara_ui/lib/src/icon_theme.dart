import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Resolves freedesktop icon names (e.g. `utilities-terminal`) to images.
///
/// Bundled assets win (they are the look Klara is designed with); any other
/// name is looked up in the installed icon themes following the freedesktop
/// icon theme layout: `<theme>/<size>/<context>/<name>.svg|png`, then
/// `/usr/share/pixmaps`. Absolute paths (an app's `Icon=/opt/x.png`) are
/// used as they are.
@immutable
class KlaraIconThemeData {
  const KlaraIconThemeData({this.assetDir = 'assets/icons'});

  final String assetDir;

  String assetFor(String iconName) => '$assetDir/$iconName.svg';
}

/// Where an icon comes from.
sealed class IconSource {
  const IconSource();
}

final class IconAsset extends IconSource {
  const IconAsset(this.asset);
  final String asset;
}

final class IconFile extends IconSource {
  const IconFile(this.path);
  final String path;
  bool get isSvg => path.toLowerCase().endsWith('.svg');
}

/// Icon lookup shared by the whole shell (cached; file checks happen once
/// per name).
class IconLookup {
  IconLookup._();

  static final IconLookup instance = IconLookup._();

  Set<String>? _assets;
  final Map<String, IconFile?> _files = {};
  List<String>? _themes;

  /// Reads the asset manifest so unknown names go to the system themes.
  Future<void> init() async {
    try {
      final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
      _assets = manifest.listAssets().toSet();
    } catch (_) {
      _assets = null;
    }
  }

  static const _sizes = ['scalable', '64x64', '48x48', '128x128', '256x256', '96x96', '72x72', '32x32', '512x512', '24x24'];
  static const _contexts = ['apps', 'places', 'mimetypes', 'devices', 'status', 'actions', 'categories', 'emblems'];

  List<String> get themeDirs => _themes ??= _findThemes();

  static List<String> _findThemes() {
    final env = Platform.environment;
    final home = env['HOME'] ?? '/';
    final dataDirs = [
      (env['XDG_DATA_HOME'] ?? '').isNotEmpty ? env['XDG_DATA_HOME']! : '$home/.local/share',
      ...((env['XDG_DATA_DIRS'] ?? '').isNotEmpty ? env['XDG_DATA_DIRS']! : '/usr/local/share:/usr/share').split(':'),
    ];
    final roots = [
      ...?env['KLARA_ICON_PATH']?.split(':'),
      '$home/.icons',
      for (final d in dataDirs) '$d/icons',
      'papirus-icon-theme',
      '../papirus-icon-theme',
    ];
    final themes = env['KLARA_ICON_THEME'] != null ? [env['KLARA_ICON_THEME']!] : const ['Papirus', 'Papirus-Light'];
    final out = <String>[];
    for (final theme in [...themes, 'hicolor', 'Adwaita']) {
      for (final r in roots) {
        if (r.isEmpty) continue;
        final dir = '$r/$theme';
        if (Directory(dir).existsSync() && !out.contains(dir)) out.add(dir);
      }
    }
    return out;
  }

  IconSource? resolve(String name, String assetDir) {
    if (name.isEmpty) return null;
    if (name.startsWith('/')) return File(name).existsSync() ? IconFile(name) : null;
    final asset = '$assetDir/$name.svg';
    final assets = _assets;
    if (assets == null || assets.contains(asset)) return IconAsset(asset);
    final f = _files.putIfAbsent(name, () => _lookup(name));
    return f;
  }

  IconFile? _lookup(String name) {
    for (final theme in themeDirs) {
      for (final size in _sizes) {
        for (final ctx in _contexts) {
          for (final ext in const ['svg', 'png']) {
            final p = '$theme/$size/$ctx/$name.$ext';
            if (File(p).existsSync()) return IconFile(p);
          }
        }
      }
    }
    for (final ext in const ['svg', 'png']) {
      final p = '/usr/share/pixmaps/$name.$ext';
      if (File(p).existsSync()) return IconFile(p);
    }
    return null;
  }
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
