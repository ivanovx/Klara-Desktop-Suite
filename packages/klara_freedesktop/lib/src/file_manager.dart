import 'dart:io';

import 'package:dbus/dbus.dart';

import 'bus_object.dart';

/// `org.freedesktop.FileManager1`: "Show in folder" of browsers and others.
class FileManagerService {
  FileManagerService({required this.showFolder, required this.showItems, required this.showInfo});

  static const busName = 'org.freedesktop.FileManager1';

  /// One request cannot bury the screen under windows.
  static const maxWindows = 10;

  final void Function(String folder) showFolder;
  final void Function(String folder, List<String> items) showItems;
  final void Function(String path) showInfo;

  late final DBusObject object = BusObject('/org/freedesktop/FileManager1', busName, methods: {
    'ShowFolders': BusMethod('ass', '', (c) => _each(_paths(c), showFolder)),
    'ShowItems': BusMethod('ass', '', (c) {
      final byFolder = <String, List<String>>{};
      for (final p in _paths(c)) {
        (byFolder[File(p).parent.path] ??= []).add(p);
      }
      return _each(byFolder.keys, (d) => showItems(d, byFolder[d]!));
    }),
    'ShowItemProperties': BusMethod('ass', '', (c) => _each(_paths(c).take(1), showInfo)),
  });

  static List<DBusValue> _each(Iterable<String> paths, void Function(String) show) {
    if (paths.isEmpty) throw const BusError('no such file', name: 'org.freedesktop.DBus.Error.FileNotFound');
    paths.take(maxWindows).forEach(show);
    return const [];
  }

  static List<String> _paths(DBusMethodCall c) => [
        for (final s in c.values[0].asStringArray())
          if (pathOf(s) case final p? when FileSystemEntity.typeSync(p) != FileSystemEntityType.notFound) p,
      ];

  /// The local path behind a `file:` address, else null.
  static String? pathOf(String uri) {
    try {
      final u = Uri.parse(uri);
      if (!u.isScheme('file') || (u.host.isNotEmpty && u.host != 'localhost' && u.host != Platform.localHostname.toLowerCase())) return null;
      final p = Uri(scheme: 'file', path: u.path).toFilePath();
      return p.length > 1 && p.endsWith('/') ? p.substring(0, p.length - 1) : p;
    } catch (_) {
      return null;
    }
  }
}
