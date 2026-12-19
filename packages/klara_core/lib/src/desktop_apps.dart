import 'dart:io';

import 'package:flutter/foundation.dart';

/// An application described by a freedesktop `.desktop` file.
@immutable
class DesktopApp {
  const DesktopApp({
    required this.id,
    required this.name,
    required this.exec,
    required this.path,
    this.icon = 'application-x-executable',
    this.mimeTypes = const [],
    this.terminal = false,
    this.noDisplay = false,
    this.workingDir,
    this.categories = const [],
    this.genericName,
  });

  /// Desktop file id, e.g. `org.gnome.TextEditor.desktop`.
  final String id;
  final String name;
  final String? genericName;

  /// The raw `Exec=` line (with field codes).
  final String exec;

  /// Path of the `.desktop` file.
  final String path;
  final String icon;
  final List<String> mimeTypes;
  final bool terminal;
  final bool noDisplay;
  final String? workingDir;
  final List<String> categories;

  @override
  bool operator ==(Object other) => other is DesktopApp && other.id == id;
  @override
  int get hashCode => id.hashCode;
}

/// Parses the `[Desktop Entry]` group of a `.desktop` file. Returns null for
/// entries that are not launchable applications.
DesktopApp? parseDesktopEntry(String id, String path, String content, {List<String> locales = const []}) {
  final values = <String, String>{};
  var inEntry = false;
  for (final raw in content.split('\n')) {
    final line = raw.trim();
    if (line.isEmpty || line.startsWith('#')) continue;
    if (line.startsWith('[')) {
      inEntry = line == '[Desktop Entry]';
      continue;
    }
    if (!inEntry) continue;
    final eq = line.indexOf('=');
    if (eq <= 0) continue;
    values[line.substring(0, eq).trim()] = line.substring(eq + 1).trim();
  }
  String? localized(String key) {
    for (final l in locales) {
      final v = values['$key[$l]'];
      if (v != null && v.isNotEmpty) return v;
    }
    return values[key];
  }

  if ((values['Type'] ?? 'Application') != 'Application') return null;
  final exec = values['Exec'];
  final name = localized('Name');
  if (exec == null || exec.isEmpty || name == null) return null;
  if (values['Hidden'] == 'true') return null;
  List<String> list(String? v) => [for (final s in (v ?? '').split(';')) if (s.trim().isNotEmpty) s.trim()];
  return DesktopApp(
    id: id,
    name: _unescape(name),
    genericName: localized('GenericName'),
    exec: exec,
    path: path,
    icon: (values['Icon'] ?? '').isEmpty ? 'application-x-executable' : values['Icon']!,
    mimeTypes: list(values['MimeType']),
    terminal: values['Terminal'] == 'true',
    noDisplay: values['NoDisplay'] == 'true',
    workingDir: values['Path'],
    categories: list(values['Categories']),
  );
}

String _unescape(String s) =>
    s.replaceAll(r'\s', ' ').replaceAll(r'\n', '\n').replaceAll(r'\t', '\t').replaceAll(r'\\', '\\');

/// Splits an `Exec=` value into argv and expands field codes for [files]
/// (Desktop Entry spec: %f %F %u %U %i %c %k; deprecated codes dropped).
/// Returns one argv per process: `%f` / `%u` start one process per file.
List<List<String>> expandExec(DesktopApp app, List<String> files) {
  final args = _splitQuoted(app.exec);
  final single = args.any((a) => a == '%f' || a == '%u');
  final batches = single && files.length > 1 ? [for (final f in files) [f]] : [files];
  return [
    for (final batch in batches)
      [
        for (final a in args)
          ...switch (a) {
            '%f' || '%u' => batch.isEmpty ? const <String>[] : [_uriOrPath(a, batch.first)],
            '%F' || '%U' => [for (final f in batch) _uriOrPath(a, f)],
            '%i' => app.icon.isEmpty ? const <String>[] : ['--icon', app.icon],
            '%c' => [app.name],
            '%k' => [app.path],
            '%d' || '%D' || '%n' || '%N' || '%v' || '%m' => const <String>[],
            _ => [a.replaceAll('%%', '%').replaceAll(RegExp(r'%[fFuUick]'), '')],
          },
      ],
  ];
}

String _uriOrPath(String code, String path) => code == '%u' || code == '%U' ? Uri.file(path).toString() : path;

List<String> _splitQuoted(String s) {
  final out = <String>[];
  final cur = StringBuffer();
  var quoted = false;
  var has = false;
  for (var i = 0; i < s.length; i++) {
    final c = s[i];
    if (quoted) {
      if (c == '\\' && i + 1 < s.length) {
        cur.write(s[++i]);
      } else if (c == '"') {
        quoted = false;
      } else {
        cur.write(c);
      }
    } else if (c == '"') {
      quoted = true;
      has = true;
    } else if (c == ' ' || c == '\t') {
      if (cur.isNotEmpty || has) out.add(cur.toString());
      cur.clear();
      has = false;
    } else {
      cur.write(c);
    }
  }
  if (cur.isNotEmpty || has) out.add(cur.toString());
  return out;
}

/// Installed applications, MIME detection and "Open With" for the shell:
/// reads `applications/*.desktop` from the XDG data dirs, the shared MIME
/// glob database and `mimeapps.list`, like any freedesktop environment.
class DesktopApps {
  DesktopApps({Map<String, String>? environment}) : _env = environment ?? Platform.environment {
    reload();
  }

  final Map<String, String> _env;
  final Map<String, DesktopApp> _apps = {};
  final Map<String, List<String>> _defaults = {};
  final Map<String, List<String>> _added = {};
  final Map<String, Set<String>> _removed = {};
  final Map<String, String> _globExt = {}; // "tar.gz" → mime
  final Map<String, String> _globName = {}; // "makefile" → mime
  final Map<String, String> _aliases = {};
  final Map<String, List<String>> _parents = {};

  String get _home => _env['HOME'] ?? '/';

  List<String> get dataDirs {
    final dataHome = (_env['XDG_DATA_HOME'] ?? '').isNotEmpty ? _env['XDG_DATA_HOME']! : '$_home/.local/share';
    final explicit = (_env['XDG_DATA_DIRS'] ?? '').isNotEmpty;
    final dirs = explicit ? _env['XDG_DATA_DIRS']! : '/usr/local/share:/usr/share';
    return [
      dataHome,
      for (final d in dirs.split(':')) if (d.isNotEmpty) d,
      // Sessions started without a full environment still find these.
      if (!explicit) ...['/var/lib/flatpak/exports/share', '$_home/.local/share/flatpak/exports/share', '/var/lib/snapd/desktop'],
    ];
  }

  List<String> get _locales {
    final lang = _env['LC_ALL'] ?? _env['LC_MESSAGES'] ?? _env['LANG'] ?? '';
    final l = lang.split('.').first;
    if (l.isEmpty || l == 'C' || l == 'POSIX') return const [];
    return [l, if (l.contains('_')) l.split('_').first];
  }

  /// Every launchable app (including NoDisplay ones, used for Open With).
  List<DesktopApp> get all => _apps.values.toList();

  /// Apps shown in Launchpad / Applications, sorted by name.
  List<DesktopApp> get visible => [for (final a in _apps.values) if (!a.noDisplay) a]
    ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

  DesktopApp? byId(String id) => _apps[id] ?? _apps['$id.desktop'];

  void reload() {
    _apps.clear();
    _defaults.clear();
    _added.clear();
    _removed.clear();
    // Earlier dirs win (user overrides system).
    for (final dir in dataDirs) {
      final appsDir = Directory('$dir/applications');
      if (!appsDir.existsSync()) continue;
      try {
        for (final e in appsDir.listSync(recursive: true, followLinks: true)) {
          if (e is! File || !e.path.endsWith('.desktop')) continue;
          final id = e.path.substring(appsDir.path.length + 1).replaceAll('/', '-');
          if (_apps.containsKey(id)) continue;
          try {
            final app = parseDesktopEntry(id, e.path, e.readAsStringSync(), locales: _locales);
            if (app != null) _apps[id] = app;
          } catch (_) {}
        }
      } catch (_) {}
    }
    _loadMimeApps();
    _loadGlobs();
  }

  void _loadMimeApps() {
    final configHome = (_env['XDG_CONFIG_HOME'] ?? '').isNotEmpty ? _env['XDG_CONFIG_HOME']! : '$_home/.config';
    final files = [
      '$configHome/klara-mimeapps.list',
      '$configHome/mimeapps.list',
      '/etc/xdg/mimeapps.list',
      for (final d in dataDirs) '$d/applications/mimeapps.list',
    ];
    for (final f in files) {
      final file = File(f);
      if (!file.existsSync()) continue;
      String? group;
      for (final raw in file.readAsLinesSync()) {
        final line = raw.trim();
        if (line.startsWith('[')) {
          group = line;
          continue;
        }
        final eq = line.indexOf('=');
        if (eq <= 0) continue;
        final mime = line.substring(0, eq).trim();
        final ids = [for (final s in line.substring(eq + 1).split(';')) if (s.trim().isNotEmpty) s.trim()];
        switch (group) {
          case '[Default Applications]':
            _defaults.putIfAbsent(mime, () => []).addAll(ids);
          case '[Added Associations]':
            _added.putIfAbsent(mime, () => []).addAll(ids);
          case '[Removed Associations]':
            _removed.putIfAbsent(mime, () => {}).addAll(ids);
        }
      }
    }
  }

  void _loadGlobs() {
    _globExt.clear();
    _globName.clear();
    _aliases.clear();
    _parents.clear();
    // Lower-priority dirs first so higher ones overwrite.
    for (final d in dataDirs.reversed) {
      final globs = File('$d/mime/globs2');
      if (globs.existsSync()) {
        final entries = <(int, String, String)>[];
        for (final line in globs.readAsLinesSync()) {
          if (line.startsWith('#')) continue;
          final parts = line.split(':');
          if (parts.length < 3) continue;
          entries.add((int.tryParse(parts[0]) ?? 50, parts[1], parts[2]));
        }
        // Lowest weight first so the strongest glob is written last.
        entries.sort((a, b) => a.$1.compareTo(b.$1));
        for (final (_, mime, glob) in entries) {
          if (glob.startsWith('*.') && !glob.substring(2).contains(RegExp(r'[*?\[]'))) {
            _globExt[glob.substring(2).toLowerCase()] = mime;
          } else if (!glob.contains(RegExp(r'[*?\[]'))) {
            _globName[glob.toLowerCase()] = mime;
          }
        }
      }
      for (final (file, map) in [('aliases', _aliases)]) {
        final f = File('$d/mime/$file');
        if (!f.existsSync()) continue;
        for (final line in f.readAsLinesSync()) {
          final p = line.split(' ');
          if (p.length == 2) map[p[0]] = p[1];
        }
      }
      final sub = File('$d/mime/subclasses');
      if (sub.existsSync()) {
        for (final line in sub.readAsLinesSync()) {
          final p = line.split(' ');
          if (p.length == 2) _parents.putIfAbsent(p[0], () => []).add(p[1]);
        }
      }
    }
  }

  /// MIME type of a file, from its name (longest matching extension wins);
  /// directories are `inode/directory`.
  String mimeTypeOf(String path, {bool isDir = false}) {
    if (isDir) return 'inode/directory';
    final name = path.substring(path.lastIndexOf('/') + 1).toLowerCase();
    final exact = _globName[name];
    if (exact != null) return exact;
    var dot = name.indexOf('.');
    while (dot >= 0 && dot < name.length - 1) {
      final m = _globExt[name.substring(dot + 1)];
      if (m != null) return m;
      dot = name.indexOf('.', dot + 1);
    }
    if (name.endsWith('.desktop')) return 'application/x-desktop';
    return _looksLikeText(path) ? 'text/plain' : 'application/octet-stream';
  }

  static bool _looksLikeText(String path) {
    try {
      final f = File(path).openSync();
      final bytes = f.readSync(512);
      f.closeSync();
      if (bytes.isEmpty) return true;
      return !bytes.contains(0);
    } catch (_) {
      return false;
    }
  }

  /// [mime] and its ancestors (e.g. `text/x-python` → `text/plain`).
  List<String> _lineage(String mime) {
    final out = <String>[];
    final queue = [_aliases[mime] ?? mime];
    while (queue.isNotEmpty) {
      final m = queue.removeAt(0);
      if (out.contains(m)) continue;
      out.add(m);
      queue.addAll(_parents[m] ?? const []);
      if (m.startsWith('text/') && m != 'text/plain') queue.add('text/plain');
    }
    if (!out.contains('application/octet-stream') && !mime.startsWith('inode/')) out.add('application/octet-stream');
    return out;
  }

  /// Apps that can open [mime], best first (default, then associations).
  List<DesktopApp> appsFor(String mime) {
    final out = <DesktopApp>[];
    void add(DesktopApp? a) {
      if (a != null && !out.contains(a)) out.add(a);
    }

    final lineage = _lineage(mime);
    for (final m in lineage) {
      for (final id in _defaults[m] ?? const <String>[]) {
        add(_apps[id]);
      }
    }
    for (final m in lineage) {
      final removed = _removed[m] ?? const <String>{};
      for (final id in _added[m] ?? const <String>[]) {
        if (!removed.contains(id)) add(_apps[id]);
      }
      for (final a in _apps.values) {
        if (a.mimeTypes.contains(m) && !removed.contains(a.id)) add(a);
      }
    }
    return out;
  }

  DesktopApp? defaultAppFor(String mime) {
    final list = appsFor(mime);
    return list.isEmpty ? null : list.first;
  }

  /// Remembers [app] as the default for [mime] (Get Info → "Open with").
  Future<void> setDefault(String mime, DesktopApp app) async {
    final configHome = (_env['XDG_CONFIG_HOME'] ?? '').isNotEmpty ? _env['XDG_CONFIG_HOME']! : '$_home/.config';
    final file = File('$configHome/mimeapps.list');
    final lines = file.existsSync() ? file.readAsLinesSync() : <String>[];
    final start = lines.indexWhere((l) => l.trim() == '[Default Applications]');
    if (start < 0) {
      lines
        ..add('[Default Applications]')
        ..add('$mime=${app.id};');
    } else {
      var end = lines.indexWhere((l) => l.trim().startsWith('['), start + 1);
      if (end < 0) end = lines.length;
      final at = lines.indexWhere((l) => l.startsWith('$mime='), start);
      if (at >= 0 && at < end) {
        lines[at] = '$mime=${app.id};';
      } else {
        lines.insert(start + 1, '$mime=${app.id};');
      }
    }
    await file.parent.create(recursive: true);
    await file.writeAsString('${lines.join('\n')}\n');
    _defaults[mime] = [app.id];
  }

  /// Starts [app] with [files]. [terminal] is the argv prefix used for
  /// `Terminal=true` apps. [environment] is merged into the child's
  /// environment (e.g. WAYLAND_DISPLAY of the Klara compositor).
  Future<void> launch(DesktopApp app, List<String> files, {List<String> terminal = const ['skal']}) async {
    for (final argv in expandExec(app, files)) {
      if (argv.isEmpty) continue;
      final cmd = app.terminal ? [...terminal, ...argv] : argv;
      final wd = app.workingDir;
      await Process.start(
        cmd.first,
        cmd.sublist(1),
        mode: ProcessStartMode.detached,
        workingDirectory: wd != null && Directory(wd).existsSync() ? wd : _home,
      );
    }
  }

  /// Runs an executable file directly.
  Future<void> runExecutable(String path) async {
    await Process.start(path, const [], mode: ProcessStartMode.detached, workingDirectory: File(path).parent.path);
  }
}
