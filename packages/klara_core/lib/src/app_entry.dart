import 'dart:ui' show Size;

import 'package:flutter/foundation.dart';

import 'menu.dart';

/// Id of the file manager. It is always running and cannot be quit:
/// it is the fallback focus context of the desktop.
const String finderAppId = 'finder';

/// The Dock icon that opens the grid of all apps; not a real app.
const String launcherAppId = 'launcher';

/// System Settings, drawn by the shell.
const String settingsAppId = 'settings';

/// An installed application, as the Dock and Pane see it.
@immutable
class AppEntry {
  const AppEntry({
    required this.id,
    required this.name,
    required this.iconName,
    this.extraMenus = const [],
    this.persistent = false,
    this.fileMenu = StandardMenus.file,
    this.editMenu = StandardMenus.edit,
    this.viewMenu = StandardMenus.view,
    this.exec,
    this.windowSize,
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

  /// Replacements for the standard File / View menus.
  final MenuBarMenu fileMenu;
  final MenuBarMenu editMenu;
  final MenuBarMenu viewMenu;

  /// Command line that starts the app as a Wayland client under Klara
  /// (argv, no shell). Null: the app is simulated or runs in-process.
  final List<String>? exec;

  /// Size of a new window the shell draws itself.
  final Size? windowSize;

  List<MenuBarMenu> get menus =>
      StandardMenus.standard(name, canQuit: !persistent, middle: extraMenus, fileMenu: fileMenu, editMenu: editMenu, viewMenu: viewMenu);
}
