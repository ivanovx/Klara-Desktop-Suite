import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:klara_core/klara_core.dart';

enum FinderViewMode { icons, list, columns, gallery }

enum FinderSort { name, modified, size, kind }

/// Case-insensitive, number-aware name order ("file 2" before "file 10").
int naturalCompare(String a, String b) {
  final ra = RegExp(r'(\d+)|(\D+)');
  final ia = ra.allMatches(a.toLowerCase()).toList();
  final ib = ra.allMatches(b.toLowerCase()).toList();
  for (var i = 0; i < ia.length && i < ib.length; i++) {
    final x = ia[i].group(0)!, y = ib[i].group(0)!;
    final nx = int.tryParse(x), ny = int.tryParse(y);
    final c = (nx != null && ny != null) ? nx.compareTo(ny) : x.compareTo(y);
    if (c != 0) return c;
  }
  return ia.length.compareTo(ib.length);
}

List<FileEntry> sortEntries(Iterable<FileEntry> list, FinderSort sort, {bool ascending = true}) {
  int byName(FileEntry a, FileEntry b) => naturalCompare(a.name, b.name);
  final out = [...list]..sort((a, b) {
      final c = switch (sort) {
        FinderSort.name => byName(a, b),
        FinderSort.modified => (a.modified ?? DateTime(0)).compareTo(b.modified ?? DateTime(0)),
        FinderSort.size => a.size.compareTo(b.size),
        FinderSort.kind => kindLabel(a).compareTo(kindLabel(b)),
      };
      final r = c != 0 ? c : byName(a, b);
      return ascending ? r : -r;
    });
  return out;
}

/// Selection inside one list of entries, with macOS click semantics:
/// click = only this, ⌘-click = toggle, ⇧-click = range from the anchor.
class Selection {
  final Set<String> paths = {};
  String? anchor;

  bool contains(FileEntry e) => paths.contains(e.path);

  void click(FileEntry e, List<FileEntry> order, {bool toggle = false, bool range = false}) {
    if (range && anchor != null) {
      final a = order.indexWhere((x) => x.path == anchor);
      final b = order.indexOf(e);
      if (a >= 0 && b >= 0) {
        if (!toggle) paths.clear();
        for (var i = a < b ? a : b; i <= (a < b ? b : a); i++) {
          paths.add(order[i].path);
        }
        return;
      }
    }
    if (toggle) {
      paths.contains(e.path) ? paths.remove(e.path) : paths.add(e.path);
    } else {
      paths
        ..clear()
        ..add(e.path);
    }
    anchor = e.path;
  }

  void only(FileEntry e) {
    paths
      ..clear()
      ..add(e.path);
    anchor = e.path;
  }

  void clear() {
    paths.clear();
    anchor = null;
  }

  /// Arrow-key move by [delta] within [order]; returns the new focus.
  FileEntry? step(List<FileEntry> order, int delta) {
    if (order.isEmpty) return null;
    final i = anchor == null ? -1 : order.indexWhere((x) => x.path == anchor);
    final next = i < 0 ? (delta > 0 ? 0 : order.length - 1) : (i + delta).clamp(0, order.length - 1);
    only(order[next]);
    return order[next];
  }

  List<FileEntry> of(List<FileEntry> order) => [for (final e in order) if (paths.contains(e.path)) e];
}

/// State of one Finder window: location, history, view and selection.
class FinderWindowState extends ChangeNotifier {
  FinderWindowState(this.files, String path, {this.mode = FinderViewMode.icons}) : _path = path {
    _columns = [path];
    _load(path);
    _updateFree();
  }

  final FileProvider files;
  String _path;
  final List<String> _back = [];
  final List<String> _forward = [];
  FinderViewMode mode;
  bool sidebar = true;
  FinderSort sort = FinderSort.name;
  bool ascending = true;
  final Selection selection = Selection();

  /// Items per row in the Icons view (set by the view, used by ↑/↓).
  int gridColumns = 1;

  /// Show dot-files (⇧⌘.).
  bool showHidden = false;

  /// Item whose name is being edited in place.
  String? renaming;

  /// Search field text; non-empty shows results instead of the folder.
  String searchQuery = '';
  List<FileEntry> _results = const [];
  bool searching = false;
  StreamSubscription<FileEntry>? _search;

  /// Paths to select once they appear (after New Folder, paste…).
  Set<String> _pendingSelect = const {};

  /// Free space on the folder's disk, for the status bar.
  int? freeBytes;

  final Map<String, List<FileEntry>> _cache = {};
  final Set<String> _loading = {};
  List<String> _columns = [];
  StreamSubscription<void>? _watch;
  Timer? _debounce;
  bool _disposed = false;

  String get path => _path;
  bool get canGoBack => _back.isNotEmpty;
  bool get canGoForward => _forward.isNotEmpty;
  bool get canGoUp => files.parentOf(_path) != _path;
  bool get loading => _loading.contains(_path);

  /// Sorted contents of the current folder (or the search results).
  List<FileEntry> get entries =>
      searchQuery.isNotEmpty ? sortEntries(_results, sort, ascending: ascending) : listOf(_path);

  bool get isSearching => searchQuery.isNotEmpty;

  List<FileEntry> listOf(String path) => sortEntries(_cache[path] ?? const [], sort, ascending: ascending);
  bool isLoading(String path) => _loading.contains(path);

  /// Columns view: folder paths shown as columns, left to right.
  List<String> get columns => List.unmodifiable(_columns);

  List<FileEntry> get selectedEntries {
    final all = <FileEntry>[if (isSearching) ..._results];
    for (final p in {_path, ..._columns}) {
      all.addAll(_cache[p] ?? const []);
    }
    final seen = <String>{};
    return [
      for (final e in all)
        if (selection.paths.contains(e.path) && seen.add(e.path)) e,
    ];
  }

  void go(String path, {bool record = true}) {
    if (path == _path) return;
    if (record) {
      _back.add(_path);
      _forward.clear();
    }
    _path = path;
    _columns = [path];
    selection.clear();
    renaming = null;
    _cancelSearch();
    _load(path);
    _updateFree();
    _notify();
  }

  // ── rename / hidden / search ─────────────────────────────────────────────

  void startRename(FileEntry e) {
    selection.only(e);
    renaming = e.path;
    _notify();
  }

  void endRename() {
    if (renaming == null) return;
    renaming = null;
    _notify();
  }

  void toggleHidden() {
    showHidden = !showHidden;
    _cache.clear();
    for (final c in _columns) {
      _load(c);
    }
    _notify();
  }

  /// Select [paths] now if loaded, else as soon as they show up.
  void selectPaths(Iterable<String> paths, {bool rename = false}) {
    final set = paths.toSet();
    final present = {for (final p in _cache.values) ...p.map((e) => e.path)};
    if (set.every(present.contains)) {
      _applySelect(set, rename: rename);
    } else {
      _pendingSelect = set;
      _renamePending = rename;
    }
    _notify();
  }

  bool _renamePending = false;

  void _applySelect(Set<String> set, {bool rename = false}) {
    selection.paths
      ..clear()
      ..addAll(set);
    selection.anchor = set.isEmpty ? null : set.last;
    if (rename && set.length == 1) renaming = set.single;
  }

  void search(String query) {
    final q = query.trim();
    if (q == searchQuery) return;
    _search?.cancel();
    searchQuery = q;
    selection.clear();
    renaming = null;
    if (q.isEmpty) {
      _cancelSearch();
      _notify();
      return;
    }
    _results = [];
    searching = true;
    _search = files.search(_path, q, hidden: showHidden).listen(
      (e) {
        _results = [..._results, e];
        _notify();
      },
      onDone: () {
        searching = false;
        _notify();
      },
    );
    _notify();
  }

  void _cancelSearch() {
    _search?.cancel();
    _search = null;
    searchQuery = '';
    _results = const [];
    searching = false;
  }

  Future<void> _updateFree() async {
    final at = _path;
    final free = await diskFree(at);
    if (_disposed || at != _path) return;
    freeBytes = free;
    _notify();
  }

  void goBack() {
    if (_back.isEmpty) return;
    final prev = _back.removeLast();
    _forward.add(_path);
    final from = _path;
    go(prev, record: false);
    _selectByPath(from);
  }

  void goForward() {
    if (_forward.isEmpty) return;
    final next = _forward.removeLast();
    _back.add(_path);
    go(next, record: false);
  }

  void goUp() {
    final parent = files.parentOf(_path);
    if (parent == _path) return;
    final from = _path;
    go(parent);
    _selectByPath(from);
  }

  void _selectByPath(String p) {
    final e = (_cache[_path] ?? const <FileEntry>[]).where((x) => x.path == p);
    if (e.isNotEmpty) {
      selection.only(e.first);
      _notify();
    }
  }

  void setMode(FinderViewMode m) {
    if (m == mode) return;
    final fromColumns = mode == FinderViewMode.columns;
    mode = m;
    // Columns rebuild from the current folder and the selection.
    final sel = selectedEntries;
    _columns = [_path];
    if (fromColumns) {
      // Items picked in deeper columns are not visible in the other views.
      final here = {for (final e in entries) e.path};
      selection.paths.removeWhere((p) => !here.contains(p));
      if (selection.anchor != null && !here.contains(selection.anchor)) selection.anchor = null;
    }
    if (m == FinderViewMode.columns && sel.length == 1 && sel.single.isDir) {
      _columns.add(sel.single.path);
      _load(sel.single.path);
    }
    if (m == FinderViewMode.gallery && selection.paths.isEmpty && entries.isNotEmpty) {
      selection.only(entries.first);
    }
    _notify();
  }

  void setSort(FinderSort s) {
    if (s == sort) {
      ascending = !ascending;
    } else {
      sort = s;
      ascending = true;
    }
    _notify();
  }

  void toggleSidebar() {
    sidebar = !sidebar;
    _notify();
  }

  void click(FileEntry e, {bool toggle = false, bool range = false}) {
    selection.click(e, entries, toggle: toggle, range: range);
    _notify();
  }

  void selectOnly(FileEntry e) {
    selection.only(e);
    _notify();
  }

  void clearSelection() {
    if (selection.paths.isEmpty) return;
    selection.clear();
    _notify();
  }

  void selectAll() {
    selection.paths
      ..clear()
      ..addAll(entries.map((e) => e.path));
    _notify();
  }

  /// Columns view: select [e] in column [column]; a folder opens a new
  /// column to the right.
  void columnSelect(int column, FileEntry e) {
    selection.only(e);
    _columns = _columns.sublist(0, (column + 1).clamp(1, _columns.length));
    if (e.isDir) {
      _columns.add(e.path);
      _load(e.path);
    }
    _notify();
  }

  /// Arrow keys. Returns true when handled.
  bool arrow({int dx = 0, int dy = 0}) {
    switch (mode) {
      case FinderViewMode.icons:
        selection.step(entries, dx + dy * gridColumns);
      case FinderViewMode.list:
        if (dy == 0) return false;
        selection.step(entries, dy);
      case FinderViewMode.gallery:
        selection.step(entries, dx != 0 ? dx : dy);
      case FinderViewMode.columns:
        _columnArrow(dx, dy);
    }
    _notify();
    return true;
  }

  void _columnArrow(int dx, int dy) {
    // The active column is the one holding the selection.
    var col = _columns.length - 1;
    for (var i = 0; i < _columns.length; i++) {
      if (listOf(_columns[i]).any(selection.contains)) col = i;
    }
    final list = listOf(_columns[col]);
    if (dy != 0) {
      final current = list.where(selection.contains).toList();
      final i = current.isEmpty ? -1 : list.indexOf(current.first);
      if (list.isEmpty) return;
      final next = i < 0 ? 0 : (i + dy).clamp(0, list.length - 1);
      columnSelect(col, list[next]);
    } else if (dx > 0) {
      if (col + 1 < _columns.length) {
        final child = listOf(_columns[col + 1]);
        if (child.isNotEmpty) columnSelect(col + 1, child.first);
      }
    } else if (dx < 0 && col > 0) {
      final parentPath = _columns[col];
      final parent = listOf(_columns[col - 1]).where((x) => x.path == parentPath);
      if (parent.isNotEmpty) columnSelect(col - 1, parent.first);
    }
  }

  Future<void> reload() async {
    for (final c in {_path, ..._columns}) {
      await _load(c, force: true);
    }
    _updateFree();
  }

  Future<void> _load(String path, {bool force = false}) async {
    if (path == _path) _rewatch();
    if (!force && _cache.containsKey(path)) return;
    _loading.add(path);
    final list = await files.list(path, hidden: showHidden);
    if (_disposed) return;
    _cache[path] = list;
    _loading.remove(path);
    // Drop selections that no longer exist.
    final all = {for (final p in _cache.values) ...p.map((e) => e.path)};
    selection.paths.removeWhere((p) => !all.contains(p) && !_results.any((e) => e.path == p));
    if (renaming != null && !all.contains(renaming)) renaming = null;
    if (_pendingSelect.isNotEmpty && _pendingSelect.every(all.contains)) {
      _applySelect(_pendingSelect, rename: _renamePending);
      _pendingSelect = const {};
      _renamePending = false;
    }
    if (mode == FinderViewMode.gallery && path == _path && selection.paths.isEmpty && list.isNotEmpty) {
      selection.only(entries.first);
    }
    _notify();
  }

  void _rewatch() {
    _watch?.cancel();
    final watched = _path;
    _watch = files.watch(watched).listen((_) {
      _debounce?.cancel();
      _debounce = Timer(const Duration(milliseconds: 250), () {
        _load(watched, force: true);
        for (final c in _columns.skip(1)) {
          _load(c, force: true);
        }
      });
    });
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _search?.cancel();
    _watch?.cancel();
    _debounce?.cancel();
    super.dispose();
  }
}

/// Free bytes on the disk holding [path] (`df`), or null if unknown.
Future<int?> diskFree(String path) async {
  try {
    if (!Directory(path).existsSync()) return null;
    final r = await Process.run('df', ['-B1', '--output=avail', path]);
    if (r.exitCode != 0) return null;
    final lines = '${r.stdout}'.trim().split('\n');
    return int.tryParse(lines.last.trim());
  } catch (_) {
    return null;
  }
}
