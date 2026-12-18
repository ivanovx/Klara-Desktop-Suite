import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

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
enum Place { desktop, home, documents, downloads, pictures, music, videos, applications, trash }

@immutable
class FileEntry {
  const FileEntry({
    required this.path,
    required this.name,
    required this.isDir,
    this.size = 0,
    this.modified,
  });

  final String path;
  final String name;
  final bool isDir;
  final int size;
  final DateTime? modified;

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
    };

String kindLabel(FileEntry e) => switch (e.kind) {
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
      FileKind.appImage => 'AppImage application',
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

/// Where Finder and the desktop get their files from. Read-only for now:
/// moving, renaming and deleting will come with the compositor (and with
/// AppImage installation) so a UI bug can never damage real files.
abstract class FileProvider {
  String pathOf(Place place);
  Future<List<FileEntry>> list(String path);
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

/// The real file system via `dart:io`.
class LocalFileProvider extends FileProvider {
  LocalFileProvider({String? home}) : home = home ?? _homeDir();

  final String home;
  static const maxEntries = 2000;

  static String _homeDir() {
    final env = Platform.environment;
    return env['HOME'] ?? env['USERPROFILE'] ?? Directory.current.path;
  }

  String _join(String a, String b) => a.endsWith(Platform.pathSeparator) ? '$a$b' : '$a${Platform.pathSeparator}$b';

  String _firstExisting(List<String> candidates) {
    for (final c in candidates) {
      if (Directory(c).existsSync()) return c;
    }
    return candidates.first;
  }

  @override
  String pathOf(Place place) {
    final env = Platform.environment;
    final oneDrive = env['OneDrive'];
    String std(String name) => _firstExisting([
          if (oneDrive != null) _join(oneDrive, name),
          _join(home, name),
        ]);
    return switch (place) {
      Place.home => home,
      Place.desktop => std('Desktop'),
      Place.documents => std('Documents'),
      Place.pictures => std('Pictures'),
      Place.downloads => _join(home, 'Downloads'),
      Place.music => _join(home, 'Music'),
      Place.videos => _join(home, 'Videos'),
      Place.applications => Platform.isWindows
          ? (env['ProgramFiles'] ?? r'C:\Program Files')
          : _firstExisting([_join(home, 'Applications'), '/usr/share/applications']),
      Place.trash => _join(_join(_join(_join(home, '.local'), 'share'), 'Trash'), 'files'),
    };
  }

  @override
  Future<List<FileEntry>> list(String path) async {
    final out = <FileEntry>[];
    try {
      await for (final e in Directory(path).list(followLinks: false)) {
        final name = nameOf(e.path);
        if (name.startsWith('.') || name.startsWith(r'$') || _hidden.contains(name.toLowerCase())) continue;
        FileStat st;
        try {
          st = await e.stat();
        } catch (_) {
          continue;
        }
        final isDir = st.type == FileSystemEntityType.directory;
        out.add(FileEntry(
          path: e.path,
          name: name,
          isDir: isDir,
          size: isDir ? 0 : st.size,
          modified: st.modified,
        ));
        if (out.length >= maxEntries) break;
      }
    } catch (_) {
      // Unreadable or missing folder: show it empty.
    }
    return out;
  }

  @override
  Stream<void> watch(String path) {
    try {
      if (!Directory(path).existsSync()) return const Stream.empty();
      return Directory(path).watch().map<void>((_) {}).handleError((Object _) {});
    } catch (_) {
      return const Stream.empty();
    }
  }

  static const _hidden = {'desktop.ini', 'thumbs.db', 'ntuser.dat', 'ntuser.ini'};

  @override
  Future<FileEntry?> stat(String path) async {
    try {
      final st = await FileStat.stat(path);
      if (st.type == FileSystemEntityType.notFound) return null;
      final isDir = st.type == FileSystemEntityType.directory;
      return FileEntry(path: path, name: nameOf(path), isDir: isDir, size: isDir ? 0 : st.size, modified: st.modified);
    } catch (_) {
      return null;
    }
  }

  @override
  String parentOf(String path) {
    final p = Directory(path).parent.path;
    return p.isEmpty ? path : p;
  }

  @override
  String nameOf(String path) {
    var p = path;
    while (p.length > 1 && (p.endsWith('/') || p.endsWith(r'\'))) {
      p = p.substring(0, p.length - 1);
    }
    final i = p.lastIndexOf(RegExp(r'[\\/]'));
    final n = i < 0 ? p : p.substring(i + 1);
    return n.isEmpty ? p : n;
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
  Future<List<FileEntry>> list(String path) async => [...?tree[path]];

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
