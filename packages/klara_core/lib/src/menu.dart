import 'package:flutter/foundation.dart';

/// One entry in a drop-down menu (Pane menus, Dock context menus).
@immutable
sealed class MenuEntry {
  const MenuEntry();
}

/// A selectable menu item. [id] is what gets dispatched to the shell.
final class MenuAction extends MenuEntry {
  const MenuAction(
    this.id,
    this.label, {
    this.shortcut,
    this.enabled = true,
    this.checked = false,
  });

  final String id;
  final String label;

  /// Display string, e.g. `⌘Q`, `⇧⌘Z`.
  final String? shortcut;
  final bool enabled;
  final bool checked;
}

final class MenuDivider extends MenuEntry {
  const MenuDivider();
}

/// A top-level menu in the Pane (e.g. `File`).
@immutable
class MenuBarMenu {
  const MenuBarMenu(this.title, this.items);

  final String title;
  final List<MenuEntry> items;
}

/// Menus every app gets unless it provides its own.
abstract final class StandardMenus {
  /// The menu behind the Klara logo (left-most in the Pane).
  static const system = MenuBarMenu('Klara', [
    MenuAction('about_klara', 'About This Klara'),
    MenuDivider(),
    MenuAction('system_settings', 'System Settings…'),
    MenuAction('pod_store', 'Pod Store…'),
    MenuDivider(),
    MenuAction('force_quit', 'Force Quit…', shortcut: '⌥⌘⎋'),
    MenuDivider(),
    MenuAction('sleep', 'Sleep'),
    MenuAction('restart', 'Restart…'),
    MenuAction('shutdown', 'Shut Down…'),
    MenuDivider(),
    MenuAction('lock', 'Lock Screen', shortcut: '⌃⌘Q'),
    MenuAction('logout', 'Log Out…', shortcut: '⇧⌘Q'),
  ]);

  static MenuBarMenu appMenu(String appName, {bool canQuit = true}) =>
      MenuBarMenu(appName, [
        MenuAction('about', 'About $appName'),
        const MenuDivider(),
        const MenuAction('settings', 'Settings…', shortcut: '⌘,'),
        const MenuDivider(),
        MenuAction('hide', 'Hide $appName', shortcut: '⌘H'),
        const MenuAction('hide_others', 'Hide Others', shortcut: '⌥⌘H'),
        const MenuAction('show_all', 'Show All'),
        const MenuDivider(),
        MenuAction('quit', 'Quit $appName', shortcut: '⌘Q', enabled: canQuit),
      ]);

  static const file = MenuBarMenu('File', [
    MenuAction('new_window', 'New Window', shortcut: '⌘N'),
    MenuAction('open', 'Open…', shortcut: '⌘O'),
    MenuDivider(),
    MenuAction('close_window', 'Close Window', shortcut: '⌘W'),
  ]);

  static const edit = MenuBarMenu('Edit', [
    MenuAction('undo', 'Undo', shortcut: '⌘Z'),
    MenuAction('redo', 'Redo', shortcut: '⇧⌘Z'),
    MenuDivider(),
    MenuAction('cut', 'Cut', shortcut: '⌘X'),
    MenuAction('copy', 'Copy', shortcut: '⌘C'),
    MenuAction('paste', 'Paste', shortcut: '⌘V'),
    MenuAction('select_all', 'Select All', shortcut: '⌘A'),
  ]);

  static const view = MenuBarMenu('View', [
    MenuAction('toggle_sidebar', 'Show Sidebar', shortcut: '⌃⌘S'),
    MenuDivider(),
    MenuAction('enter_fullscreen', 'Enter Full Screen', shortcut: '⌃⌘F'),
  ]);

  /// File and View menus of the file manager.
  static const finderFile = MenuBarMenu('File', [
    MenuAction('new_window', 'New Finder Window', shortcut: '⌘N'),
    MenuAction('open', 'Open', shortcut: '⌘O'),
    MenuDivider(),
    MenuAction('quick_look', 'Quick Look', shortcut: '⌘Y'),
    MenuAction('get_info', 'Get Info', shortcut: '⌘I', enabled: false),
    MenuDivider(),
    MenuAction('close_window', 'Close Window', shortcut: '⌘W'),
  ]);

  static const finderView = MenuBarMenu('View', [
    MenuAction('view_icons', 'as Icons', shortcut: '⌘1'),
    MenuAction('view_list', 'as List', shortcut: '⌘2'),
    MenuAction('view_columns', 'as Columns', shortcut: '⌘3'),
    MenuAction('view_gallery', 'as Gallery', shortcut: '⌘4'),
    MenuDivider(),
    MenuAction('toggle_sidebar', 'Hide Sidebar', shortcut: '⌃⌘S'),
    MenuDivider(),
    MenuAction('enter_fullscreen', 'Enter Full Screen', shortcut: '⌃⌘F'),
  ]);

  static const go = MenuBarMenu('Go', [
    MenuAction('go_back', 'Back', shortcut: '⌘['),
    MenuAction('go_forward', 'Forward', shortcut: '⌘]'),
    MenuDivider(),
    MenuAction('go_recents', 'Recents', shortcut: '⇧⌘F'),
    MenuAction('go_documents', 'Documents', shortcut: '⇧⌘O'),
    MenuAction('go_desktop', 'Desktop', shortcut: '⇧⌘D'),
    MenuAction('go_downloads', 'Downloads', shortcut: '⌥⌘L'),
    MenuAction('go_home', 'Home', shortcut: '⇧⌘H'),
    MenuAction('go_applications', 'Applications', shortcut: '⇧⌘A'),
  ]);

  static const window = MenuBarMenu('Window', [
    MenuAction('minimize', 'Minimize', shortcut: '⌘M'),
    MenuAction('zoom', 'Zoom'),
    MenuDivider(),
    MenuAction('bring_all_to_front', 'Bring All to Front'),
  ]);

  static const help = MenuBarMenu('Help', [
    MenuAction('help', 'Klara Help'),
  ]);

  /// `AppName File Edit View [middle…] Window Help`
  static List<MenuBarMenu> standard(
    String appName, {
    bool canQuit = true,
    List<MenuBarMenu> middle = const [],
    MenuBarMenu fileMenu = file,
    MenuBarMenu viewMenu = view,
  }) =>
      [appMenu(appName, canQuit: canQuit), fileMenu, edit, viewMenu, ...middle, window, help];
}
