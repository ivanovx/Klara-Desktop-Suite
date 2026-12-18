import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// A failed file operation, with a message fit for an alert.
class FileOpException implements Exception {
  FileOpException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// What to do when the destination already holds an item of that name.
enum ConflictChoice { replace, keepBoth, skip, stop }

/// Asked once per name clash during copy / move. [applyToAll] lets the UI
/// remember the answer for the rest of the operation.
typedef ConflictResolver = Future<({ConflictChoice choice, bool applyToAll})> Function(
    String name, String destDir, bool isDir);

/// One item that was copied or moved.
@immutable
class Transfer {
  const Transfer(this.from, this.to);

  final String from;
  final String to;
}

/// One item in the freedesktop Trash.
@immutable
class TrashRecord {
  const TrashRecord({required this.original, required this.trashed, required this.info, this.deleted});

  /// Where the item lived before it was trashed.
  final String original;

  /// `<trash>/files/<name>`.
  final String trashed;

  /// `<trash>/info/<name>.trashinfo`.
  final String info;
  final DateTime? deleted;
}

/// File operations on the real file system, following macOS Finder
/// semantics (naming of copies, "Keep Both", Trash with Put Back) and the
/// freedesktop.org Trash specification (`$XDG_DATA_HOME/Trash`), so items
/// trashed here show up in other Linux file managers and vice versa.
///
/// Copies use `cp -a` (keeps permissions, times and symlinks); moves use
/// rename(2) and fall back to copy + delete across file systems.
class FileOps {
  FileOps({String? trashDir}) : trashDir = trashDir ?? defaultTrashDir();

  /// `$XDG_DATA_HOME/Trash` (normally `~/.local/share/Trash`).
  final String trashDir;

  String get trashFiles => '$trashDir/files';
  String get trashInfo => '$trashDir/info';

  static String defaultTrashDir() {
    final env = Platform.environment;
    final data = env['XDG_DATA_HOME'];
    final home = env['HOME'] ?? Directory.current.path;
    return '${(data == null || data.isEmpty) ? '$home/.local/share' : data}/Trash';
  }

  // ── naming ───────────────────────────────────────────────────────────────

  static String nameOf(String path) {
    var p = path;
    while (p.length > 1 && p.endsWith('/')) {
      p = p.substring(0, p.length - 1);
    }
    return p.substring(p.lastIndexOf('/') + 1);
  }

  static String dirOf(String path) {
    final i = path.lastIndexOf('/');
    return i <= 0 ? '/' : path.substring(0, i);
  }

  static String join(String dir, String name) => dir.endsWith('/') ? '$dir$name' : '$dir/$name';

  /// Splits `photo.final.jpg` → (`photo.final`, `.jpg`); folders and
  /// dot-files keep their whole name as the stem.
  static (String, String) splitExt(String name, {bool isDir = false}) {
    if (isDir) return (name, '');
    final dot = name.lastIndexOf('.');
    if (dot <= 0) return (name, '');
    return (name.substring(0, dot), name.substring(dot));
  }

  static bool _exists(String path) => FileSystemEntity.typeSync(path, followLinks: false) != FileSystemEntityType.notFound;

  /// A free name in [dir] for [name]: `name 2.ext`, `name 3.ext`… (Finder's
  /// "Keep Both"), or with [copy] `name copy.ext`, `name copy 2.ext`
  /// (Finder's Duplicate).
  static String uniqueName(String dir, String name, {bool isDir = false, bool copy = false}) {
    if (!copy && !_exists(join(dir, name))) return name;
    final (stem, ext) = splitExt(name, isDir: isDir);
    final base = copy ? '$stem copy' : stem;
    if (copy && !_exists(join(dir, '$base$ext'))) return '$base$ext';
    for (var n = 2;; n++) {
      final candidate = '$base $n$ext';
      if (!_exists(join(dir, candidate))) return candidate;
    }
  }

  /// Checks a name typed by the user; returns an error message or null.
  static String? validateName(String name) {
    if (name.trim().isEmpty) return 'Please enter a name.';
    if (name.contains('/')) return 'The name “$name” contains a “/”, which can’t be used in a file name.';
    if (name == '.' || name == '..') return 'The name “$name” is reserved by the system.';
    if (name.length > 255) return 'The name is too long.';
    return null;
  }

  // ── create / rename ──────────────────────────────────────────────────────

  Future<String> newFolder(String dir, {String name = 'untitled folder'}) async {
    final path = join(dir, uniqueName(dir, name, isDir: true));
    try {
      await Directory(path).create();
    } on FileSystemException catch (e) {
      throw FileOpException('The folder couldn’t be created: ${_reason(e)}');
    }
    return path;
  }

  /// Creates an empty file (`New Document`).
  Future<String> newFile(String dir, {String name = 'untitled.txt'}) async {
    final path = join(dir, uniqueName(dir, name));
    try {
      await File(path).create(exclusive: true);
    } on FileSystemException catch (e) {
      throw FileOpException('The document couldn’t be created: ${_reason(e)}');
    }
    return path;
  }

  /// Renames [path] in place; returns the new path.
  Future<String> rename(String path, String newName) async {
    final err = validateName(newName);
    if (err != null) throw FileOpException(err);
    if (newName == nameOf(path)) return path;
    final dest = join(dirOf(path), newName);
    // Changing only the case is allowed (same inode on case-insensitive fs).
    if (_exists(dest) && dest.toLowerCase() != path.toLowerCase()) {
      throw FileOpException('The name “$newName” is already taken. Please choose a different name.');
    }
    try {
      await _entity(path).rename(dest);
    } on FileSystemException catch (e) {
      throw FileOpException('“${nameOf(path)}” couldn’t be renamed: ${_reason(e)}');
    }
    return dest;
  }

  // ── copy / move ──────────────────────────────────────────────────────────

  /// Copies [sources] into [destDir]. A clash asks [onConflict] (default:
  /// keep both). Returns what was copied.
  Future<List<Transfer>> copy(
    List<String> sources,
    String destDir, {
    ConflictResolver? onConflict,
    void Function(int done, int total)? progress,
  }) =>
      _transfer(sources, destDir, move: false, onConflict: onConflict, progress: progress);

  Future<List<Transfer>> move(
    List<String> sources,
    String destDir, {
    ConflictResolver? onConflict,
    void Function(int done, int total)? progress,
  }) =>
      _transfer(sources, destDir, move: true, onConflict: onConflict, progress: progress);

  /// Finder's Duplicate (⌘D): `name copy` next to each item.
  Future<List<Transfer>> duplicate(List<String> sources) async {
    final out = <Transfer>[];
    for (final src in sources) {
      final dir = dirOf(src);
      final dest = join(dir, uniqueName(dir, nameOf(src), isDir: _isDir(src), copy: true));
      await _cp(src, dest);
      out.add(Transfer(src, dest));
    }
    return out;
  }

  Future<List<Transfer>> _transfer(
    List<String> sources,
    String destDir, {
    required bool move,
    ConflictResolver? onConflict,
    void Function(int done, int total)? progress,
  }) async {
    if (!_isDir(destDir)) throw FileOpException('The destination folder doesn’t exist.');
    final out = <Transfer>[];
    ConflictChoice? remembered;
    var done = 0;
    for (final src in sources) {
      progress?.call(done, sources.length);
      if (!_exists(src)) {
        done++;
        continue;
      }
      final name = nameOf(src);
      final isDir = _isDir(src);
      if (isDir && _isInside(destDir, src)) {
        throw FileOpException('The folder “$name” can’t be ${move ? 'moved' : 'copied'} into itself.');
      }
      var dest = join(destDir, name);
      if (move && dest == src) {
        done++;
        continue; // dropped where it already is
      }
      if (_exists(dest)) {
        var choice = remembered;
        if (choice == null) {
          if (onConflict == null) {
            choice = ConflictChoice.keepBoth;
          } else {
            final r = await onConflict(name, destDir, isDir);
            choice = r.choice;
            if (r.applyToAll) remembered = choice;
          }
        }
        switch (choice) {
          case ConflictChoice.stop:
            return out;
          case ConflictChoice.skip:
            done++;
            continue;
          case ConflictChoice.keepBoth:
            dest = join(destDir, uniqueName(destDir, name, isDir: isDir));
          case ConflictChoice.replace:
            if (dest == src) {
              done++;
              continue;
            }
            await _rmrf(dest);
        }
      }
      if (move) {
        await _mv(src, dest);
      } else {
        await _cp(src, dest);
      }
      out.add(Transfer(src, dest));
      done++;
    }
    progress?.call(done, sources.length);
    return out;
  }

  // ── Trash ────────────────────────────────────────────────────────────────

  bool isInTrash(String path) => path == trashFiles || path.startsWith('$trashFiles/');

  /// Moves [paths] to the Trash and writes their `.trashinfo`.
  Future<List<TrashRecord>> trash(List<String> paths) async {
    await Directory(trashFiles).create(recursive: true);
    await Directory(trashInfo).create(recursive: true);
    final out = <TrashRecord>[];
    for (final p in paths) {
      if (!_exists(p) || isInTrash(p)) continue;
      // The info file is created first, exclusively, to claim the name.
      final isDir = _isDir(p);
      final (stem, ext) = splitExt(nameOf(p), isDir: isDir);
      late File info;
      late String name;
      for (var n = 1;; n++) {
        name = n == 1 ? '$stem$ext' : '$stem $n$ext';
        if (_exists('$trashFiles/$name')) continue;
        info = File('$trashInfo/$name.trashinfo');
        try {
          await info.create(exclusive: true); // claims the name
          break;
        } on FileSystemException {
          continue;
        }
      }
      final now = DateTime.now();
      await info.writeAsString('[Trash Info]\nPath=${_encodePath(p)}\nDeletionDate=${_isoLocal(now)}\n');
      final dest = '$trashFiles/$name';
      try {
        await _mv(p, dest);
      } catch (e) {
        await info.delete();
        rethrow;
      }
      out.add(TrashRecord(original: p, trashed: dest, info: info.path, deleted: now));
    }
    return out;
  }

  /// The Trash record of an item in `<trash>/files`, read from its info file.
  Future<TrashRecord?> trashRecordOf(String trashed) async {
    final name = nameOf(trashed);
    final info = File('$trashInfo/$name.trashinfo');
    if (!await info.exists()) return null;
    String? path;
    DateTime? date;
    for (final line in await info.readAsLines()) {
      if (line.startsWith('Path=')) path = _decodePath(line.substring(5));
      if (line.startsWith('DeletionDate=')) date = DateTime.tryParse(line.substring(13));
    }
    if (path == null) return null;
    return TrashRecord(original: path, trashed: trashed, info: info.path, deleted: date);
  }

  /// Puts trashed items back where they came from (Finder's Put Back).
  /// Missing parent folders are recreated; a clash keeps both.
  Future<List<Transfer>> putBack(List<TrashRecord> records) async {
    final out = <Transfer>[];
    for (final r in records) {
      if (!_exists(r.trashed)) continue;
      final dir = dirOf(r.original);
      await Directory(dir).create(recursive: true);
      final dest = join(dir, uniqueName(dir, nameOf(r.original), isDir: _isDir(r.trashed)));
      await _mv(r.trashed, dest);
      final info = File(r.info);
      if (await info.exists()) await info.delete();
      out.add(Transfer(r.trashed, dest));
    }
    return out;
  }

  /// Deletes [paths] for good (also cleans their Trash info).
  Future<void> deleteForever(List<String> paths) async {
    for (final p in paths) {
      await _rmrf(p);
      if (isInTrash(p) && dirOf(p) == trashFiles) {
        final info = File('$trashInfo/${nameOf(p)}.trashinfo');
        if (await info.exists()) await info.delete();
      }
    }
  }

  Future<void> emptyTrash() async {
    for (final dir in [trashFiles, trashInfo, '$trashDir/expunged']) {
      final d = Directory(dir);
      if (!await d.exists()) continue;
      await for (final e in d.list(followLinks: false)) {
        await _rmrf(e.path);
      }
    }
  }

  bool trashIsEmpty() {
    final d = Directory(trashFiles);
    if (!d.existsSync()) return true;
    return d.listSync(followLinks: false).isEmpty;
  }

  // ── archives ─────────────────────────────────────────────────────────────

  /// Finder's Compress: `name.zip` for one item, `Archive.zip` for several.
  Future<String> compress(List<String> paths) async {
    if (paths.isEmpty) throw FileOpException('Nothing to compress.');
    final dir = dirOf(paths.first);
    final name = paths.length == 1 ? '${nameOf(paths.first)}.zip' : 'Archive.zip';
    final dest = join(dir, uniqueName(dir, name));
    final r = await Process.run('zip', ['-r', '-y', '-q', dest, '--', ...paths.map(nameOf)], workingDirectory: dir);
    if (r.exitCode != 0) throw FileOpException('The archive couldn’t be created: ${r.stderr}'.trim());
    return dest;
  }

  static bool isArchive(String name) {
    final n = name.toLowerCase();
    return n.endsWith('.zip') ||
        n.endsWith('.tar') ||
        n.endsWith('.tar.gz') ||
        n.endsWith('.tgz') ||
        n.endsWith('.tar.xz') ||
        n.endsWith('.txz') ||
        n.endsWith('.tar.bz2') ||
        n.endsWith('.tbz2') ||
        n.endsWith('.tar.zst');
  }

  /// Expands an archive next to itself, into a folder named after it (like
  /// Archive Utility). Returns the new folder.
  Future<String> extract(String archive) async {
    final dir = dirOf(archive);
    var stem = nameOf(archive);
    for (final ext in ['.tar.gz', '.tar.xz', '.tar.bz2', '.tar.zst', '.tgz', '.txz', '.tbz2', '.zip', '.tar']) {
      if (stem.toLowerCase().endsWith(ext)) {
        stem = stem.substring(0, stem.length - ext.length);
        break;
      }
    }
    final dest = join(dir, uniqueName(dir, stem, isDir: true));
    await Directory(dest).create();
    final ProcessResult r;
    if (archive.toLowerCase().endsWith('.zip')) {
      r = await Process.run('unzip', ['-q', archive, '-d', dest]);
    } else {
      r = await Process.run('tar', ['-xf', archive, '-C', dest]);
    }
    if (r.exitCode != 0) {
      await _rmrf(dest);
      throw FileOpException('“${nameOf(archive)}” couldn’t be expanded: ${r.stderr}'.trim());
    }
    // A single top-level folder inside: use it instead of a wrapper.
    final inner = Directory(dest).listSync();
    if (inner.length == 1 && inner.single is Directory) {
      final only = inner.single.path;
      final target = join(dir, uniqueName(dir, nameOf(only), isDir: true));
      await Directory(only).rename(target);
      await Directory(dest).delete();
      return target;
    }
    return dest;
  }

  // ── info ─────────────────────────────────────────────────────────────────

  /// Total size of a file or folder tree, in bytes (Get Info).
  static Future<int> sizeOf(String path) async {
    final type = await FileSystemEntity.type(path, followLinks: false);
    if (type == FileSystemEntityType.file) return (await File(path).length());
    if (type != FileSystemEntityType.directory) return 0;
    var total = 0;
    try {
      await for (final e in Directory(path).list(recursive: true, followLinks: false)) {
        if (e is File) {
          try {
            total += await e.length();
          } catch (_) {}
        }
      }
    } catch (_) {}
    return total;
  }

  // ── primitives ───────────────────────────────────────────────────────────

  static bool _isDir(String p) => FileSystemEntity.typeSync(p, followLinks: false) == FileSystemEntityType.directory;

  /// Whether [path] is [dir] or inside it.
  static bool _isInside(String path, String dir) => path == dir || path.startsWith(dir.endsWith('/') ? dir : '$dir/');

  static FileSystemEntity _entity(String p) => switch (FileSystemEntity.typeSync(p, followLinks: false)) {
        FileSystemEntityType.directory => Directory(p),
        FileSystemEntityType.link => Link(p),
        _ => File(p),
      };

  Future<void> _cp(String src, String dest) async {
    final r = await Process.run('cp', ['-a', '--reflink=auto', '--', src, dest]);
    if (r.exitCode != 0) {
      throw FileOpException('“${nameOf(src)}” couldn’t be copied: ${_stderr(r)}');
    }
  }

  Future<void> _mv(String src, String dest) async {
    try {
      await _entity(src).rename(dest);
    } on FileSystemException catch (e) {
      // EXDEV: different file system → copy, then delete the original.
      if (e.osError?.errorCode == 18) {
        await _cp(src, dest);
        await _rmrf(src);
        return;
      }
      throw FileOpException('“${nameOf(src)}” couldn’t be moved: ${_reason(e)}');
    }
  }

  static Future<void> _rmrf(String p) async {
    try {
      await _entity(p).delete(recursive: true);
    } on FileSystemException catch (e) {
      if (e.osError?.errorCode == 2) return; // already gone
      throw FileOpException('“${nameOf(p)}” couldn’t be deleted: ${_reason(e)}');
    }
  }

  static String _reason(FileSystemException e) {
    final code = e.osError?.errorCode;
    return switch (code) {
      1 || 13 => 'you don’t have permission.',
      2 => 'it no longer exists.',
      17 => 'an item with that name already exists.',
      28 => 'there isn’t enough free space.',
      30 => 'the disk is read-only.',
      39 => 'the folder isn’t empty.',
      _ => e.osError?.message ?? e.message,
    };
  }

  static String _stderr(ProcessResult r) {
    final s = '${r.stderr}'.trim();
    if (s.contains('Permission denied')) return 'you don’t have permission.';
    if (s.contains('No space left')) return 'there isn’t enough free space.';
    return s.isEmpty ? 'error ${r.exitCode}' : s;
  }

  static String _isoLocal(DateTime t) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${t.year}-${two(t.month)}-${two(t.day)}T${two(t.hour)}:${two(t.minute)}:${two(t.second)}';
  }

  /// Trash spec: `Path=` is URL-escaped (RFC 2396), '/' kept.
  static String _encodePath(String p) => Uri(path: p).toString();

  static String _decodePath(String s) {
    try {
      return Uri.decodeFull(s);
    } catch (_) {
      return s;
    }
  }
}
