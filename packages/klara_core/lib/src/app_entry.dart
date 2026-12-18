import 'package:flutter/foundation.dart';

import 'menu.dart';

/// Id of the file manager. It is always running and cannot be quit:
/// it is the fallback focus context of the desktop.
const String finderAppId = 'finder';

/// An installed application, as the Dock and Pane see it.
@immutable
class AppEntry {
  const AppEntry({
    required this.id,
    required this.name,
    required this.iconName,
    this.extraMenus = const [],
    this.persistent = false,
  });

  final String id;
  final String name;

  /// Freedesktop icon name (e.g. `utilities-terminal`), resolved against the
  /// active icon theme by the UI layer.
  final String iconName;

  /// App-specific menus inserted between `View` and `Window`.
  final List<MenuBarMenu> extraMenus;

  /// Persistent apps (Finder) are always running and cannot be quit.
  final bool persistent;

  List<MenuBarMenu> get menus =>
      StandardMenus.standard(name, canQuit: !persistent, middle: extraMenus);
}
