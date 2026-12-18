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
    fileMenu: StandardMenus.finderFile,
    editMenu: StandardMenus.finderEdit,
    viewMenu: StandardMenus.finderView,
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

/// Catalog when Sora runs inside the Klara compositor: apps that exist as
/// real programs get a command line and start as Wayland clients.
///
/// * `KLARA_TERMINAL` – argv for Skal's terminal (default `foot`);
/// * `KLARA_DEMO_CLIENT` – path of `klara-demo-client`, shown as "Demo".
List<AppEntry> klaraCatalog(Map<String, String> env) {
  final terminal = (env['KLARA_TERMINAL'] ?? 'foot').split(' ').where((s) => s.isNotEmpty).toList();
  final demo = env['KLARA_DEMO_CLIENT'];
  return [
    for (final a in demoCatalog)
      if (a.id == 'skal') _withExec(a, terminal) else a,
    if (demo != null && demo.isNotEmpty)
      AppEntry(id: 'klara.demo', name: 'Demo', iconName: 'application-x-executable', exec: [demo]),
  ];
}

List<String> klaraPinned(Map<String, String> env) => [
      ...demoPinned,
      if ((env['KLARA_DEMO_CLIENT'] ?? '').isNotEmpty) 'klara.demo',
    ];

AppEntry _withExec(AppEntry a, List<String> exec) => AppEntry(
      id: a.id,
      name: a.name,
      iconName: a.iconName,
      extraMenus: a.extraMenus,
      persistent: a.persistent,
      fileMenu: a.fileMenu,
      editMenu: a.editMenu,
      viewMenu: a.viewMenu,
      exec: exec,
    );
