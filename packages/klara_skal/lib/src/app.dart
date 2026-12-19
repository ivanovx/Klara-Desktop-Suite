import 'dart:ui' show Size;

import 'package:klara_core/klara_core.dart';

const String skalAppId = 'skal';

/// Skal as Dock and Pane see it.
const AppEntry skalApp = AppEntry(
  id: skalAppId,
  name: 'Skal',
  iconName: 'utilities-terminal',
  windowSize: Size(720, 480),
  fileMenu: MenuBarMenu('Shell', [
    MenuAction('new_window', 'New Window', shortcut: '⌘N'),
    MenuAction('new_tab', 'New Tab', shortcut: '⌘T'),
    MenuDivider(),
    MenuAction('split_right', 'Split Right', shortcut: '⌘D'),
    MenuAction('split_down', 'Split Down', shortcut: '⇧⌘D'),
    MenuDivider(),
    MenuAction('close_pane', 'Close', shortcut: '⌘W'),
    MenuAction('close_window', 'Close Window', shortcut: '⇧⌘W'),
  ]),
  editMenu: MenuBarMenu('Edit', [
    MenuAction('copy', 'Copy', shortcut: '⌘C'),
    MenuAction('paste', 'Paste', shortcut: '⌘V'),
    MenuAction('select_all', 'Select All', shortcut: '⌘A'),
    MenuDivider(),
    MenuAction('find', 'Find…', shortcut: '⌘F'),
    MenuAction('find_next', 'Find Next', shortcut: '⌘G'),
    MenuAction('find_previous', 'Find Previous', shortcut: '⇧⌘G'),
    MenuDivider(),
    MenuAction('clear', 'Clear to Start', shortcut: '⌘K'),
  ]),
  viewMenu: MenuBarMenu('View', [
    MenuAction('font_default', 'Default Font Size', shortcut: '⌘0'),
    MenuAction('font_bigger', 'Bigger', shortcut: '⌘+'),
    MenuAction('font_smaller', 'Smaller', shortcut: '⌘−'),
    MenuDivider(),
    MenuAction('next_tab', 'Show Next Tab', shortcut: '⇧⌘]'),
    MenuAction('previous_tab', 'Show Previous Tab', shortcut: '⇧⌘['),
    MenuAction('next_pane', 'Select Next Pane', shortcut: '⌘]'),
    MenuAction('previous_pane', 'Select Previous Pane', shortcut: '⌘['),
    MenuDivider(),
    MenuAction('enter_fullscreen', 'Enter Full Screen', shortcut: '⌃⌘F'),
  ]),
);
