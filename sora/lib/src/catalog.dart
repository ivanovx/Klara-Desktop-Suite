import 'package:klara_core/klara_core.dart';
import 'package:klara_skal/klara_skal.dart';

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
  AppEntry(id: launcherAppId, name: 'Launchpad', iconName: 'appgrid'),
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
  skalApp,
  AppEntry(id: settingsAppId, name: 'System Settings', iconName: 'org.gnome.Settings'),
];

/// Dock order, mirroring the reference screenshot's layout.
const List<String> demoPinned = [
  finderAppId,
  launcherAppId,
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
  skalAppId,
  settingsAppId,
];

/// Catalog when Sora runs inside the Klara compositor: apps that exist as
/// real programs get a command line and start as Wayland clients.
///
/// * `KLARA_DEMO_CLIENT` – path of `klara-demo-client`, shown as "Demo".
List<AppEntry> klaraCatalog(Map<String, String> env) {
  final demo = env['KLARA_DEMO_CLIENT'];
  return [
    ...demoCatalog,
    if (demo != null && demo.isNotEmpty)
      AppEntry(id: 'klara.demo', name: 'Demo', iconName: 'application-x-executable', exec: [demo]),
  ];
}

List<String> klaraPinned(Map<String, String> env) => [
      ...demoPinned,
      if ((env['KLARA_DEMO_CLIENT'] ?? '').isNotEmpty) 'klara.demo',
    ];
