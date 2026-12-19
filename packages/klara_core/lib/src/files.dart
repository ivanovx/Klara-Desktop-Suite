import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'file_ops.dart';

/// Broad kind of a file, used for icons, Quick Look and "Kind" columns.
enum FileKind {
  folder,
  image,
  text,
  code,
  pdf,
  audio,
  video,
  archive,
  document,
  spreadsheet,
  presentation,
  executable,
  appImage,
  other,
}

/// Well-known places shown in the Finder sidebar.
enum Place { desktop, home, documents, downloads, pictures, music, videos, applications, trash, computer }

/// A mounted disk or location shown under "Locations" in the sidebar.
@immutable
class Volume {
  const Volume(this.name, this.path, {this.icon = 'drive-harddisk', this.removable = false});

  final String name;
  final String path;
  final String icon;
  final bool removable;
}

/// Payload of a drag of files (Finder, desktop) onto a folder, the
/// desktop, a sidebar place or the Trash in the Dock.
@immutable
class FileDrag {
  const FileDrag(this.paths, {this.source});

  final List<String> paths;

  /// Where the drag started (a folder path), to recognise in-place drops.
  final String? source;
}

@immutable
class FileEntry {
  const FileEntry({
    required this.path,
    required this.name,
    required this.isDir,
    this.size = 0,
    this.modified,
    this.label,
    this.icon,
    this.isLink = false,
    this.executable = false,
  });

  final String path;
  final String name;
  final bool isDir;
  final int size;
  final DateTime? modified;

  /// Name to show instead of [name] (e.g. an app's Name= for a `.desktop`).
  final String? label;

  /// Icon name or path overriding the kind icon (e.g. an app's Icon=).
  final String? icon;
  final bool isLink;

  /// A regular file with the execute bit set.
  final bool executable;

  String get displayName => label ?? name;
  bool get hidden => name.startsWith('.');

  String get extension {
    final dot = name.lastIndexOf('.');
    return dot <= 0 ? '' : name.substring(dot + 1).toLowerCase();
  }

  FileKind get kind => kindFor(name, isDir);

  @override
  bool operator ==(Object other) => other is FileEntry && other.path == path;
  @override
  int get hashCode => path.hashCode;
}

const _image = {'png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp', 'ico'};
const _svgLike = {'svg'};
const _text = {'txt', 'md', 'log', 'csv', 'ini', 'cfg', 'conf', 'yaml', 'yml', 'toml', 'rtf'};
const _code = {
  'dart', 'py', 'js', 'ts', 'c', 'h', 'cpp', 'hpp', 'cc', 'rs', 'go', 'java', 'kt', 'swift', 'sh', 'bash', //
  'ps1', 'bat', 'cmd', 'rb', 'lua', 'cs', 'php', 'sql', 'cmake', 'gradle',
};
const _web = {'html', 'htm', 'xml', 'css'};
const _json = {'json', 'jsonc', 'lock'};
const _audio = {'mp3', 'wav', 'flac', 'ogg', 'm4a', 'aac', 'opus'};
const _video = {'mp4', 'mkv', 'webm', 'mov', 'avi'};
const _archive = {'zip', 'tar', 'gz', 'xz', 'bz2', '7z', 'rar', 'deb', 'rpm', 'zst'};
const _doc = {'doc', 'docx', 'odt'};
const _sheet = {'xls', 'xlsx', 'ods'};
const _slides = {'ppt', 'pptx', 'odp'};
const _exe = {'exe', 'msi', 'bin', 'run'};

FileKind kindFor(String name, bool isDir) {
  if (isDir) return FileKind.folder;
  final dot = name.lastIndexOf('.');
  final ext = dot <= 0 ? '' : name.substring(dot + 1).toLowerCase();
  if (ext == 'appimage') return FileKind.appImage;
  if (_image.contains(ext) || _svgLike.contains(ext)) return FileKind.image;
  if (_text.contains(ext)) return FileKind.text;
  if (_code.contains(ext) || _web.contains(ext) || _json.contains(ext)) return FileKind.code;
  if (ext == 'pdf') return FileKind.pdf;
  if (_audio.contains(ext)) return FileKind.audio;
  if (_video.contains(ext)) return FileKind.video;
  if (_archive.contains(ext)) return FileKind.archive;
  if (_doc.contains(ext)) return FileKind.document;
  if (_sheet.contains(ext)) return FileKind.spreadsheet;
  if (_slides.contains(ext)) return FileKind.presentation;
  if (_exe.contains(ext)) return FileKind.executable;
  return FileKind.other;
}

/// Freedesktop icon name for an entry (resolved by the icon theme).
String iconNameFor(FileEntry e, {Place? place}) {
  if (place != null) return placeIcon(place);
  if (e.icon != null) return e.icon!;
  if (e.isDir) {
    switch (e.name.toLowerCase()) {
      case 'desktop':
        return 'user-desktop';
      case 'documents':
        return 'folder-documents';
      case 'downloads':
        return 'folder-download';
      case 'pictures':
        return 'folder-pictures';
      case 'music':
        return 'folder-music';
      case 'videos':
        return 'folder-videos';
    }
    return 'folder';
  }
  final ext = e.extension;
  if (_web.contains(ext)) return 'text-html';
  if (_json.contains(ext)) return 'application-json';
  return switch (e.kind) {
    FileKind.folder => 'folder',
    FileKind.image => 'image-x-generic',
    FileKind.text => 'text-x-generic',
    FileKind.code => 'text-x-script',
    FileKind.pdf => 'application-pdf',
    FileKind.audio => 'audio-x-generic',
    FileKind.video => 'video-x-generic',
    FileKind.archive => 'package-x-generic',
    FileKind.document => 'x-office-document',
    FileKind.spreadsheet => 'x-office-spreadsheet',
    FileKind.presentation => 'x-office-presentation',
    FileKind.executable => 'application-x-executable',
    FileKind.appImage => 'application-x-executable',
    FileKind.other => 'unknown',
  };
}

String placeIcon(Place p) => switch (p) {
      Place.desktop => 'user-desktop',
      Place.home => 'user-home',
      Place.documents => 'folder-documents',
      Place.downloads => 'folder-download',
      Place.pictures => 'folder-pictures',
      Place.music => 'folder-music',
      Place.videos => 'folder-videos',
      Place.applications => 'folder',
      Place.trash => 'user-trash',
      Place.computer => 'drive-harddisk',
    };

String placeLabel(Place p) => switch (p) {
      Place.desktop => 'Desktop',
      Place.home => 'Home',
      Place.documents => 'Documents',
      Place.downloads => 'Downloads',
      Place.pictures => 'Pictures',
      Place.music => 'Music',
      Place.videos => 'Videos',
      Place.applications => 'Applications',
      Place.trash => 'Trash',
      Place.computer => 'Computer',
    };

String kindLabel(FileEntry e) => (e.name.endsWith('.desktop') || e.kind == FileKind.appImage) && e.label != null ? 'Application' : switch (e.kind) {
      FileKind.folder => 'Folder',
      FileKind.image => '${e.extension.toUpperCase()} image',
      FileKind.text => 'Plain text',
      FileKind.code => '${e.extension.toUpperCase()} source',
      FileKind.pdf => 'PDF document',
      FileKind.audio => 'Audio',
      FileKind.video => 'Video',
      FileKind.archive => 'Archive',
      FileKind.document => 'Document',
      FileKind.spreadsheet => 'Spreadsheet',
      FileKind.presentation => 'Presentation',
      FileKind.executable => 'Program',
      FileKind.appImage => 'Application (not installed)',
      FileKind.other => e.extension.isEmpty ? 'Document' : '${e.extension.toUpperCase()} file',
    };

String formatSize(int bytes) {
  if (bytes < 1000) return '$bytes bytes';
  const units = ['KB', 'MB', 'GB', 'TB'];
  var v = bytes / 1000;
  var u = 0;
  while (v >= 1000 && u < units.length - 1) {
    v /= 1000;
    u++;
  }
  return '${v.toStringAsFixed(v < 10 ? 1 : 0)} ${units[u]}';
}

/// Where Finder and the desktop get their files from (listing, watching,
/// searching). Changing files is [FileOps]' job.
abstract class FileProvider {
  String pathOf(Place place);
  Future<List<FileEntry>> list(String path, {bool hidden = false});

  /// Mounted disks and locations for the sidebar.
  List<Volume> volumes() => const [];

  /// Items under [root] whose name contains [query] (case-insensitive),
  /// breadth-first, at most [limit] results.
  Stream<FileEntry> search(String root, String query, {int limit = 500, bool hidden = false}) async* {
    final q = query.toLowerCase();
    if (q.isEmpty) return;
    final queue = [root];
    var found = 0;
    var visited = 0;
    while (queue.isNotEmpty && found < limit && visited < 20000) {
      final dir = queue.removeAt(0);
      visited++;
      for (final e in await list(dir, hidden: hidden)) {
        if (e.displayName.toLowerCase().contains(q) || e.name.toLowerCase().contains(q)) {
          found++;
          yield e;
          if (found >= limit) return;
        }
        if (e.isDir && !e.isLink) queue.add(e.path);
      }
    }
  }
  Future<FileEntry?> stat(String path);
  String parentOf(String path);
  String nameOf(String path);

  /// Fires (debounced by the caller) when [path]'s contents change.
  Stream<void> watch(String path) => const Stream.empty();

  /// Path segments from the root, for the path bar and Columns view.
  List<String> ancestors(String path) {
    final out = <String>[];
    var p = path;
    while (true) {
      out.insert(0, p);
      final parent = parentOf(p);
      if (parent == p) break;
      p = parent;
    }
    return out;
  }
}

/// The real file system via `dart:io`, laid out the freedesktop way:
/// places from `xdg-user-dirs`, the Trash in `$XDG_DATA_HOME/Trash`,
/// applications in `~/Applications` (AppImages).
class LocalFileProvider extends FileProvider {
  LocalFileProvider({String? home, Map<String, String>? environment})
      : _env = environment ?? Platform.environment,
        home = home ?? _homeDir(environment ?? Platform.environment) {
    _userDirs = _readUserDirs();
  }

  final Map<String, String> _env;
  final String home;

  /// Name and icon of the application in a file (an installed AppImage),
  /// shown instead of the file's own.
  ({String name, String? icon})? Function(String path)? appInfo;
  late final Map<String, String> _userDirs;
  static const maxEntries = 5000;

  static String _homeDir(Map<String, String> env) => env['HOME'] ?? env['USERPROFILE'] ?? Directory.current.path;

  String _join(String a, String b) => a.endsWith('/') ? '$a$b' : '$a/$b';

  /// `~/.config/user-dirs.dirs`: XDG_DESKTOP_DIR="$HOME/Desktop" …
  Map<String, String> _readUserDirs() {
    final out = <String, String>{};
    final config = (_env['XDG_CONFIG_HOME'] ?? '').isNotEmpty ? _env['XDG_CONFIG_HOME']! : _join(home, '.config');
    final f = File(_join(config, 'user-dirs.dirs'));
    if (!f.existsSync()) return out;
    for (final line in f.readAsLinesSync()) {
      final m = RegExp(r'^XDG_(\w+)_DIR="(.*)"$').firstMatch(line.trim());
      if (m == null) continue;
      out[m.group(1)!] = m.group(2)!.replaceFirst(r'$HOME', home);
    }
    return out;
  }

  String _xdg(String key, String fallback) {
    final p = _userDirs[key];
    return p != null && p.isNotEmpty && p != home ? p : _join(home, fallback);
  }

  @override
  String pathOf(Place place) => switch (place) {
        Place.home => home,
        Place.desktop => _xdg('DESKTOP', 'Desktop'),
        Place.documents => _xdg('DOCUMENTS', 'Documents'),
        Place.pictures => _xdg('PICTURES', 'Pictures'),
        Place.downloads => _xdg('DOWNLOAD', 'Downloads'),
        Place.music => _xdg('MUSIC', 'Music'),
        Place.videos => _xdg('VIDEOS', 'Videos'),
        Place.applications => _join(home, 'Applications'),
        Place.trash => '${FileOps.defaultTrashDir()}/files',
        Place.computer => '/',
      };

  /// Creates the standard folders that are missing (first run).
  void ensurePlaces() {
    for (final p in [Place.applications, Place.desktop, Place.documents, Place.downloads, Place.pictures, Place.music, Place.videos]) {
      try {
        Directory(pathOf(p)).createSync(recursive: true);
      } catch (_) {}
    }
  }

  @override
  List<Volume> volumes() {
    final out = <Volume>[];
    final user = _env['USER'] ?? home.split('/').last;
    for (final base in ['/media/$user', '/run/media/$user', '/media', '/mnt']) {
      final d = Directory(base);
      if (!d.existsSync()) continue;
      try {
        for (final e in d.listSync(followLinks: false)) {
          if (e is! Directory) continue;
          final name = nameOf(e.path);
          if (name == user || name.startsWith('.') || name == 'wsl' || name == 'wslg') continue;
          if (out.any((v) => v.path == e.path)) continue;
          // Only mount points with something in them.
          try {
            if (e.listSync().isEmpty) continue;
          } catch (_) {
            continue;
          }
          final drive = base == '/mnt' && name.length == 1 ? '${name.toUpperCase()}:' : name;
          out.add(Volume(drive, e.path, icon: 'drive-harddisk', removable: base != '/mnt'));
        }
      } catch (_) {}
    }
    return out;
  }

  @override
  Future<List<FileEntry>> list(String path, {bool hidden = false}) async {
    final out = <FileEntry>[];
    try {
      await for (final e in Directory(path).list(followLinks: false)) {
        final name = nameOf(e.path);
        if (!hidden && (name.startsWith('.') || name.endsWith('~'))) continue;
        final entry = await _entry(e.path, name);
        if (entry != null) out.add(entry);
        if (out.length >= maxEntries) break;
      }
    } catch (_) {
      // Unreadable or missing folder: show it empty.
    }
    return out;
  }

  Future<FileEntry?> _entry(String path, String name) async {
    FileStat st;
    var isLink = false;
    try {
      st = await FileStat.stat(path); // follows links
      if (st.type == FileSystemEntityType.notFound) {
        st = await Link(path).stat();
      }
      isLink = await FileSystemEntity.isLink(path);
    } catch (_) {
      return null;
    }
    final isDir = st.type == FileSystemEntityType.directory;
    String? label;
    String? icon;
    if (!isDir && name.endsWith('.desktop')) {
      (label, icon) = _desktopInfo(path);
    } else if (!isDir && appInfo != null) {
      final app = appInfo!(path);
      (label, icon) = (app?.name, app?.icon);
    }
    return FileEntry(
      path: path,
      name: name,
      isDir: isDir,
      size: isDir ? 0 : st.size,
      modified: st.modified,
      label: label,
      icon: icon,
      isLink: isLink,
      executable: !isDir && (st.mode & 0x49) != 0, // any x bit (0111)
    );
  }

  static final Map<String, (String?, String?)> _desktopCache = {};

  (String?, String?) _desktopInfo(String path) => _desktopCache.putIfAbsent(path, () {
        try {
          String? name, icon;
          var inEntry = false;
          for (final line in File(path).readAsLinesSync()) {
            final t = line.trim();
            if (t.startsWith('[')) {
              if (inEntry) break;
              inEntry = t == '[Desktop Entry]';
            } else if (inEntry && t.startsWith('Name=')) {
              name ??= t.substring(5);
            } else if (inEntry && t.startsWith('Icon=')) {
              icon ??= t.substring(5);
            }
          }
          return (name, icon);
        } catch (_) {
          return (null, null);
        }
      });

  @override
  Stream<void> watch(String path) {
    try {
      if (!Directory(path).existsSync()) return const Stream.empty();
      return Directory(path).watch().map<void>((_) {}).handleError((Object _) {});
    } catch (_) {
      return const Stream.empty();
    }
  }

  @override
  Future<FileEntry?> stat(String path) => _entry(path, nameOf(path));

  @override
  String parentOf(String path) {
    if (path == '/') return '/';
    final i = path.lastIndexOf('/');
    return i <= 0 ? '/' : path.substring(0, i);
  }

  @override
  String nameOf(String path) {
    var p = path;
    while (p.length > 1 && p.endsWith('/')) {
      p = p.substring(0, p.length - 1);
    }
    if (p == '/') return '/';
    return p.substring(p.lastIndexOf('/') + 1);
  }
}

/// In-memory tree for tests.
class MemoryFileProvider extends FileProvider {
  MemoryFileProvider(this.tree);

  /// path → children (files have no entry or an empty list but are listed
  /// in [files]).
  final Map<String, List<FileEntry>> tree;

  @override
  String pathOf(Place place) => '/home/${placeLabel(place).toLowerCase()}';

  @override
  Future<List<FileEntry>> list(String path, {bool hidden = false}) async => [
        for (final e in tree[path] ?? const <FileEntry>[])
          if (hidden || !e.hidden) e,
      ];

  @override
  Future<FileEntry?> stat(String path) async {
    for (final list in tree.values) {
      for (final e in list) {
        if (e.path == path) return e;
      }
    }
    return tree.containsKey(path) ? FileEntry(path: path, name: nameOf(path), isDir: true) : null;
  }

  @override
  String parentOf(String path) {
    final i = path.lastIndexOf('/');
    if (i <= 0) return '/';
    return path.substring(0, i);
  }

  @override
  String nameOf(String path) => path == '/' ? '/' : path.substring(path.lastIndexOf('/') + 1);
}
