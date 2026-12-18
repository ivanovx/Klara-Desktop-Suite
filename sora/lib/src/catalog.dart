import 'package:klara_core/klara_core.dart';

/// Demo app catalog. On Klara proper this comes from `.desktop` files and
/// Pod containers; icon names are freedesktop names from the icon theme.
const List<AppEntry> demoCatalog = [
  AppEntry(
    id: finderAppId,
    name: 'Finder',
    iconName: 'system-file-manager',
    persistent: true,
    extraMenus: [StandardMenus.go],
  ),
  AppEntry(id: 'launcher', name: 'Launchpad', iconName: 'appgrid'),
  AppEntry(id: 'browser', name: 'Browser', iconName: 'org.gnome.Epiphany'),
  AppEntry(id: 'messages', name: 'Messages', iconName: 'internet-chat'),
  AppEntry(id: 'mail', name: 'Mail', iconName: 'internet-mail'),
  AppEntry(id: 'maps', name: 'Maps', iconName: 'maps'),
  AppEntry(id: 'photos', name: 'Photos', iconName: 'org.gnome.Photos'),
  AppEntry(id: 'calls', name: 'Calls', iconName: 'org.gnome.Calls'),
  AppEntry(id: 'calendar', name: 'Calendar', iconName: 'office-calendar'),
  AppEntry(id: 'contacts', name: 'Contacts', iconName: 'gnome-contacts'),
  AppEntry(id: 'reminders', name: 'Reminders', iconName: 'gnome-todo'),
  AppEntry(id: 'notes', name: 'Notes', iconName: 'org.gnome.Notes'),
  AppEntry(id: 'music', name: 'Music', iconName: 'gnome-music'),
  AppEntry(id: 'impress', name: 'Presentations', iconName: 'libreoffice-impress'),
  AppEntry(id: 'calc', name: 'Spreadsheets', iconName: 'libreoffice-calc'),
  AppEntry(id: 'writer', name: 'Documents', iconName: 'libreoffice-writer'),
  AppEntry(id: 'store', name: 'Pod Store', iconName: 'org.gnome.Software'),
  AppEntry(
    id: 'skal',
    name: 'Skal',
    iconName: 'utilities-terminal',
    extraMenus: [
      MenuBarMenu('Shell', [
        MenuAction('new_window', 'New Window', shortcut: '⌘N'),
        MenuAction('new_tab', 'New Tab', shortcut: '⌘T'),
        MenuDivider(),
        MenuAction('close_window', 'Close Window', shortcut: '⇧⌘W'),
      ]),
    ],
  ),
  AppEntry(id: 'settings', name: 'System Settings', iconName: 'org.gnome.Settings'),
];

/// Dock order, mirroring the reference screenshot's layout.
const List<String> demoPinned = [
  finderAppId,
  'launcher',
  'browser',
  'messages',
  'mail',
  'maps',
  'photos',
  'calls',
  'calendar',
  'contacts',
  'reminders',
  'notes',
  'music',
  'impress',
  'calc',
  'writer',
  'store',
  'skal',
  'settings',
];
