import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:klara_core/klara_core.dart';
import 'package:klara_pod/klara_pod.dart';

import 'finder_state.dart';

/// What Quick Look is showing.
class QuickLookState {
  QuickLookState(this.items, this.index);

  final List<FileEntry> items;
  int index;

  FileEntry get current => items[index];
}

/// An alert / question sheet (conflicts, confirmations, errors).
class FinderDialog {
  FinderDialog({
    required this.title,
    this.message,
    required this.buttons,
    this.defaultButton,
    this.cancelButton,
    this.applyToAll = false,
    this.icon = 'dialog-warning',
  });

  final String title;
  final String? message;

  /// Left to right; the default (blue) one is usually last.
  final List<String> buttons;
  final int? defaultButton;
  final int? cancelButton;

  /// Show an "Apply to All" check box.
  final bool applyToAll;
  final String icon;
  bool applyChecked = false;
  final Completer<(int, bool)> _done = Completer();

  void answer(int button) {
    if (!_done.isCompleted) _done.complete((button, applyChecked));
  }
}

/// Get Info panel content.
class InfoState {
  InfoState(this.entry);

  final FileEntry entry;
  int? totalSize;
  int? itemCount;
  String? mime;
  String? permissions;
  DateTime? accessed;
  DesktopApp? openWith;
  List<DesktopApp> apps = const [];
}

/// A long operation in progress (copy / move / trash).
class OperationProgress {
  OperationProgress(this.label, this.total);

  final String label;
  final int total;
  int done = 0;
}

class _Undo {
  _Undo(this.label, this.undo, this.redo);

  final String label;
  final Future<void> Function() undo;
  final Future<void> Function() redo;
}

/// The live desktop: contents of the Desktop folder, icon positions and
/// selection.
class DesktopModel extends ChangeNotifier {
  DesktopModel(this.files) {
    path = files.pathOf(Place.desktop);
    reload();
    _watch = files.watch(path).listen((_) {
      _debounce?.cancel();
      _debounce = Timer(const Duration(milliseconds: 150), reload);
    });
  }

  final FileProvider files;
  late final String path;
  List<FileEntry> entries = const [];
  final Selection selection = Selection();

  /// Positions the user dragged icons to (top-left of the cell), by path.
  final Map<String, Offset> positions = {};

  /// Item whose name is being edited.
  String? renaming;
  Set<String> _pendingSelect = const {};
  bool _renamePending = false;
  StreamSubscription<void>? _watch;
  Timer? _debounce;
  bool _disposed = false;

  Future<void> reload() async {
    final list = await files.list(path);
    if (_disposed) return;
    entries = sortEntries(list, FinderSort.name);
    final alive = {for (final e in entries) e.path};
    selection.paths.removeWhere((p) => !alive.contains(p));
    positions.removeWhere((p, _) => !alive.contains(p));
    if (renaming != null && !alive.contains(renaming)) renaming = null;
    if (_pendingSelect.isNotEmpty && _pendingSelect.every(alive.contains)) {
      _select(_pendingSelect, rename: _renamePending);
      _pendingSelect = const {};
    }
    notifyListeners();
  }

  void click(FileEntry e, {bool toggle = false, bool range = false}) {
    selection.click(e, entries, toggle: toggle, range: range);
    notifyListeners();
  }

  void select(Iterable<FileEntry> list, {bool add = false}) {
    if (!add) selection.paths.clear();
    selection.paths.addAll(list.map((e) => e.path));
    notifyListeners();
  }

  void selectPaths(Iterable<String> paths, {bool rename = false}) {
    final set = paths.toSet();
    final alive = {for (final e in entries) e.path};
    if (set.every(alive.contains)) {
      _select(set, rename: rename);
      notifyListeners();
    } else {
      _pendingSelect = set;
      _renamePending = rename;
    }
  }

  void _select(Set<String> set, {bool rename = false}) {
    selection.paths
      ..clear()
      ..addAll(set);
    selection.anchor = set.isEmpty ? null : set.last;
    if (rename && set.length == 1) renaming = set.single;
  }

  void startRename(FileEntry e) {
    selection.only(e);
    renaming = e.path;
    notifyListeners();
  }

  void endRename() {
    if (renaming == null) return;
    renaming = null;
    notifyListeners();
  }

  void clearSelection() {
    if (selection.paths.isEmpty) return;
    selection.clear();
    notifyListeners();
  }

  void step(int delta) {
    selection.step(entries, delta);
    notifyListeners();
  }

  void placeAll(Map<String, Offset> cellTopLefts) {
    positions.addAll(cellTopLefts);
    notifyListeners();
  }

  /// "Clean Up": forget dragged positions.
  void cleanUp() {
    positions.clear();
    notifyListeners();
  }

  List<FileEntry> get selectedEntries => selection.of(entries);

  @override
  void dispose() {
    _disposed = true;
    _watch?.cancel();
    _debounce?.cancel();
    super.dispose();
  }
}

/// Finder as an in-process app of the shell.
///
/// Finder windows are ordinary [ShellWindow]s with `appId == finderAppId`
/// (so Dock, Exposé, Spaces and Genie treat them like any app window); the
/// service keeps a [FinderWindowState] per window id and draws its body.
///
/// Everything that changes files goes through [ops] and is undoable (⌘Z):
/// new folder, rename, copy / paste, move (drag), duplicate, alias,
/// compress, Move to Trash / Put Back. Deleting immediately and emptying the
/// Trash ask first and cannot be undone.
class FinderService extends ChangeNotifier {
  FinderService({
    required this.shell,
    required this.files,
    FileOps? ops,
    DesktopApps? apps,
    this.pods,
    this.terminal = const ['skal'],
    this.onOpenTerminal,
  })  : ops = ops ?? FileOps(),
        _apps = apps,
        desktop = DesktopModel(files) {
    shell.registerMenuHandler(finderAppId, handleMenu);
    shell.addListener(_onShell);
    _podEvents = pods?.events.listen(_onPod);
    pods?.addListener(_onPods);
    _watchTrash();
  }

  final ShellController shell;
  final FileProvider files;
  final FileOps ops;
  final DesktopModel desktop;

  /// Installed AppImages (Applications) and installing more.
  final PodService? pods;
  StreamSubscription<PodEvent>? _podEvents;
  List<String> _podLook = const [];

  /// argv prefix for `Terminal=true` apps and "Open in Terminal".
  final List<String> terminal;

  /// Opens a terminal window in a folder; null starts [terminal].
  final void Function(String dir)? onOpenTerminal;
  final Map<int, FinderWindowState> _states = {};

  DesktopApps? _apps;

  /// Installed applications (read lazily: the scan touches many files).
  DesktopApps get apps => _apps ??= DesktopApps();

  QuickLookState? _quickLook;
  QuickLookState? get quickLook => _quickLook;

  /// The desktop (not a Finder window) is the keyboard target: set by a
  /// click on the desktop, cleared when any window gets focus.
  bool _desktopActive = false;
  bool get desktopActive => _desktopActive;

  // Clipboard: copied / cut items (also put on the system clipboard as text).
  List<String> _clipboard = const [];
  bool _clipboardCut = false;
  bool get canPaste => _clipboard.isNotEmpty;

  final List<_Undo> _undo = [];
  final List<_Undo> _redo = [];
  String? get undoLabel => _undo.isEmpty ? null : _undo.last.label;
  String? get redoLabel => _redo.isEmpty ? null : _redo.last.label;

  final List<FinderDialog> _dialogs = [];
  FinderDialog? get dialog => _dialogs.isEmpty ? null : _dialogs.first;

  InfoState? _info;
  InfoState? get info => _info;

  /// Quick Look or Get Info is over the windows.
  bool get overlayOpen => _info != null || _quickLook != null;

  OperationProgress? _progress;
  OperationProgress? get progress => _progress;

  /// Trash holds something (Dock icon, Empty Trash).
  final ValueNotifier<bool> trashFull = ValueNotifier(false);
  StreamSubscription<void>? _trashWatch;

  /// State of Finder window [windowId]; windows the service did not open
  /// itself (e.g. activating Finder with no window) start at Home.
  FinderWindowState stateFor(int windowId) => _states.putIfAbsent(windowId, () => _create(windowId, pathOf(Place.home)));

  FinderWindowState _create(int windowId, String path) {
    final s = FinderWindowState(files, path);
    s.addListener(() => shell.setWindowTitle(windowId, s.isSearching ? 'Searching “${s.searchQuery}”' : titleFor(s.path)));
    return s;
  }

  /// Window title / sidebar label of a folder.
  String titleFor(String path) {
    final p = placeFor(path);
    if (p != null) return placeLabel(p);
    for (final v in files.volumes()) {
      if (v.path == path) return v.name;
    }
    return files.nameOf(path);
  }

  Place? placeFor(String path) {
    for (final p in Place.values) {
      if (pathOf(p) == path) return p;
    }
    return null;
  }

  /// Path of [place]; the Trash is the one [ops] manages.
  String pathOf(Place place) => place == Place.trash ? ops.trashFiles : files.pathOf(place);

  bool isTrash(String path) => path == ops.trashFiles;
  bool inTrash(String path) => ops.isInTrash(path);

  /// Open [path] in a new Finder window on the current Space.
  int openFolder(String path, {Iterable<String> select = const []}) {
    final id = shell.openWindow(finderAppId, title: titleFor(path));
    _states[id]?.dispose();
    final s = _states[id] = _create(id, path);
    if (select.isNotEmpty) s.selectPaths(select);
    _desktopActive = false;
    notifyListeners();
    return id;
  }

  int openPlace(Place place) => openFolder(pathOf(place));

  /// Show [path] selected in its folder (Show in Finder / Show Original).
  void reveal(String path) => openFolder(files.parentOf(path), select: [path]);

  // ── opening ──────────────────────────────────────────────────────────────

  /// Double-click / ⌘O on [e]: folders open (in [from] if given), apps and
  /// documents launch, archives expand next to themselves.
  Future<void> openEntry(FileEntry e, {FinderWindowState? from, List<FileEntry>? siblings}) async {
    if (e.isDir) {
      from != null ? from.go(e.path) : openFolder(e.path);
      return;
    }
    if (inTrash(e.path)) {
      await alert('“${e.displayName}” is in the Trash.', 'To use this item, first drag it out of the Trash.');
      return;
    }
    final installed = pods?.appAt(e.path);
    if (installed != null) return pods!.launch(installed.packageId);
    if (e.kind == FileKind.appImage && (pods?.available ?? false)) return _openImage(e);
    if (e.name.endsWith('.desktop')) {
      final app = parseDesktopEntry(e.name, e.path, await File(e.path).readAsString());
      if (app != null) return _launch(app, const []);
    }
    if (FileOps.isArchive(e.name)) {
      await _run('Expanding “${e.name}”', () async {
        final out = await ops.extract(e.path);
        _selectIn(files.parentOf(e.path), [out]);
      });
      return;
    }
    final mime = apps.mimeTypeOf(e.path);
    final app = apps.defaultAppFor(mime) ?? _podAppsFor(mime).firstOrNull;
    if (app != null) return _launch(app, [e.path]);
    if (e.executable || e.kind == FileKind.appImage) {
      final (b, _) = await ask(FinderDialog(
        title: '“${e.displayName}” is a program.',
        message: 'Do you want to run it? Only run programs you trust.',
        buttons: ['Cancel', 'Run'],
        cancelButton: 0,
        defaultButton: 1,
      ));
      if (b == 1) await _guard(() => apps.runExecutable(e.path));
      return;
    }
    // No app: preview it, like Finder does for types it can show.
    final list = siblings ?? [e];
    showQuickLook(list, list.indexOf(e).clamp(0, list.length - 1));
  }

  /// Apps that can open all of [entries], best first.
  List<DesktopApp> appsForEntries(List<FileEntry> entries) {
    if (entries.isEmpty) return const [];
    List<DesktopApp>? common;
    for (final e in entries) {
      final mime = apps.mimeTypeOf(e.path, isDir: e.isDir);
      final list = [...apps.appsFor(mime), ..._podAppsFor(mime)];
      common = common == null ? list : [for (final a in common) if (list.contains(a)) a];
    }
    return common ?? const [];
  }

  Future<void> openWith(DesktopApp app, List<FileEntry> entries) => _launch(app, [for (final e in entries) e.path]);

  Future<void> _launch(DesktopApp app, List<String> paths) async {
    if (app.id.startsWith(_podPrefix)) {
      for (final p in paths) {
        await pods?.launch(app.id.substring(_podPrefix.length), uri: Uri.file(p).toString());
      }
      return;
    }
    await _guard(() => apps.launch(app, paths, terminal: terminal));
  }

  // ── AppImages ────────────────────────────────────────────────────────────

  static const _podPrefix = 'pod:';

  /// Installed AppImages that open [mime], for Open With.
  List<DesktopApp> _podAppsFor(String mime) => [
        for (final a in pods?.apps ?? const <PodApp>[])
          if (a.mimeTypes.contains(mime))
            DesktopApp(id: '$_podPrefix${a.packageId}', name: a.name, exec: '', path: a.filePath, icon: a.iconPath ?? 'application-x-executable'),
      ];

  static bool _isImage(String path) => path.toLowerCase().endsWith('.appimage');

  /// Opening an AppImage outside Applications: like opening a .dmg, offer
  /// to put the app where it belongs.
  Future<void> _openImage(FileEntry e) async {
    final (b, _) = await ask(FinderDialog(
      title: '“${e.displayName}” is an application that isn’t installed.',
      message: 'Install it to copy it to your Applications folder. Only install applications you trust.',
      buttons: const ['Cancel', 'Install'],
      cancelButton: 0,
      defaultButton: 1,
      icon: 'application-x-executable',
    ));
    if (b == 1) await installApps([e.path]);
  }

  /// Copies AppImages into Applications and shows them there.
  Future<void> installApps(List<String> paths) async {
    final done = <String>[];
    for (final p in paths) {
      await _run('Installing “${files.nameOf(p)}”', () async {
        try {
          final app = await _install(p);
          if (app != null) done.add(app.filePath);
        } on BusException catch (e) {
          await alert('“${files.nameOf(p)}” can’t be installed.', e.message);
        }
      });
    }
    if (done.isEmpty) return;
    final dir = pathOf(Place.applications);
    if (_states.values.any((s) => s.path == dir)) {
      _selectIn(dir, done);
    } else {
      openFolder(dir, select: done);
    }
  }

  Future<PodApp?> _install(String path) async {
    try {
      return await pods!.install(path);
    } on BusException catch (e) {
      if (e.code != 'already_installed') rethrow;
      final d = e.detail ?? const {};
      String version(String key) => (d[key] as String? ?? '').isEmpty ? 'unknown version' : 'version ${d[key]}';
      final (b, _) = await ask(FinderDialog(
        title: '“${d['name'] ?? files.nameOf(path)}” is already installed.',
        message: 'Replace ${version('installed_version')} with ${version('new_version')}?',
        buttons: const ['Cancel', 'Replace'],
        cancelButton: 0,
        defaultButton: 1,
      ));
      return b == 1 ? pods!.install(path, replace: true) : null;
    }
  }

  Future<void> uninstallApp(PodApp app) async {
    final (b, _) = await ask(FinderDialog(
      title: 'Are you sure you want to uninstall “${app.name}”?',
      message: '${app.isRunning ? 'It is open and will quit without saving. ' : ''}The application will be deleted immediately. Your documents and its settings stay.',
      buttons: const ['Cancel', 'Uninstall'],
      cancelButton: 0,
      defaultButton: 1,
    ));
    if (b != 1) return;
    await _run('Uninstalling “${app.name}”', () async {
      try {
        await pods!.uninstall(app.packageId);
      } on BusException catch (e) {
        await alert('“${app.name}” can’t be uninstalled.', e.message);
      }
    });
  }

  void _onPod(PodEvent e) {
    if (e is! PodLaunchFailed) return;
    final name = pods?.app(e.packageId)?.name ?? e.packageId;
    // The last lines usually say what went wrong.
    final lines = e.detail.trim().split('\n');
    final tail = lines.skip(lines.length > 6 ? lines.length - 6 : 0).join('\n');
    alert('“$name” can’t be opened.', tail.isEmpty ? 'It quit unexpectedly (${e.reason}).' : tail);
  }

  /// Names and icons in Applications come from the catalog.
  void _onPods() {
    final look = [for (final a in pods!.apps) '${a.filePath}|${a.name}|${a.iconPath}'];
    if (listEquals(look, _podLook)) return;
    _podLook = look;
    _refreshAll();
  }

  /// Opens a terminal in [dir] (the folder's context menu).
  Future<void> openTerminal(String dir) => _guard(() async {
        final open = onOpenTerminal;
        if (open != null) return open(dir);
        await Process.start(terminal.first, terminal.sublist(1), workingDirectory: dir, mode: ProcessStartMode.detached);
      });

  // ── Quick Look ───────────────────────────────────────────────────────────

  void showQuickLook(List<FileEntry> items, [int index = 0]) {
    if (items.isEmpty) return;
    _quickLook = QuickLookState(items, index.clamp(0, items.length - 1));
    notifyListeners();
  }

  void closeQuickLook() {
    if (_quickLook == null) return;
    _quickLook = null;
    notifyListeners();
  }

  void stepQuickLook(int delta) {
    final q = _quickLook;
    if (q == null || q.items.length < 2) return;
    q.index = (q.index + delta) % q.items.length;
    if (q.index < 0) q.index += q.items.length;
    notifyListeners();
  }

  // ── focus ────────────────────────────────────────────────────────────────

  /// A click on the empty desktop.
  void activateDesktop() {
    _desktopActive = true;
    shell.focusDesktop();
    notifyListeners();
  }

  /// State of the Finder window that has keyboard focus, if any.
  FinderWindowState? get activeWindow {
    if (shell.focusedAppId != finderAppId || _desktopActive) return null;
    final w = shell.topWindowOf(finderAppId);
    return w == null ? null : stateFor(w.id);
  }

  void _onShell() {
    final alive = {for (final w in shell.windows) w.id};
    for (final id in _states.keys.where((id) => !alive.contains(id)).toList()) {
      _states.remove(id)?.dispose();
    }
    if (_desktopActive && shell.focusedAppId != finderAppId) {
      _desktopActive = false;
      notifyListeners();
    }
  }

  /// A Finder window was clicked.
  void windowFocused() {
    if (!_desktopActive) return;
    _desktopActive = false;
    notifyListeners();
  }

  /// Folder that keyboard commands act on (active window or the desktop).
  String get _targetDir => activeWindow?.path ?? desktop.path;

  List<FileEntry> selectionOf(FinderWindowState? s) => s?.selectedEntries ?? desktop.selectedEntries;

  // ── dialogs ──────────────────────────────────────────────────────────────

  /// Shows [d] (queued behind any open one); completes with the button
  /// index and the Apply to All state.
  Future<(int, bool)> ask(FinderDialog d) {
    _dialogs.add(d);
    shell.setModal(this, true);
    notifyListeners();
    return d._done.future.whenComplete(() {
      _dialogs.remove(d);
      shell.setModal(this, _dialogs.isNotEmpty);
      notifyListeners();
    });
  }

  Future<void> alert(String title, [String? message]) =>
      ask(FinderDialog(title: title, message: message, buttons: const ['OK'], defaultButton: 0, cancelButton: 0));

  Future<({ConflictChoice choice, bool applyToAll})> _conflict(String name, String dir, bool isDir, bool moving) async {
    final (b, all) = await ask(FinderDialog(
      title: 'An item named “$name” already exists in this location.',
      message: 'Do you want to replace it with the one you’re ${moving ? 'moving' : 'copying'}?',
      buttons: const ['Stop', 'Keep Both', 'Replace'],
      cancelButton: 0,
      defaultButton: 1,
      applyToAll: true,
    ));
    final choice = switch (b) {
      1 => ConflictChoice.keepBoth,
      2 => ConflictChoice.replace,
      _ => ConflictChoice.stop,
    };
    return (choice: choice, applyToAll: all);
  }

  Future<void> _guard(Future<void> Function() body) async {
    try {
      await body();
    } on FileOpException catch (e) {
      await alert('The operation can’t be completed.', e.message);
    } on ProcessException catch (e) {
      await alert('The application can’t be opened.', e.message);
    } on FileSystemException catch (e) {
      await alert('The operation can’t be completed.', e.osError?.message ?? e.message);
    }
  }

  /// Runs [body] with a progress panel if it takes longer than a moment.
  Future<void> _run(String label, Future<void> Function() body, {int total = 1}) async {
    final p = OperationProgress(label, total);
    final show = Timer(const Duration(milliseconds: 400), () {
      _progress = p;
      notifyListeners();
    });
    try {
      await _guard(body);
    } finally {
      show.cancel();
      if (_progress == p) {
        _progress = null;
        notifyListeners();
      }
      _refreshAll();
    }
  }

  void _progressed(int done, int total) {
    final p = _progress;
    if (p != null) {
      p.done = done;
      notifyListeners();
    }
  }

  void _refreshAll() {
    desktop.reload();
    for (final s in _states.values) {
      s.reload();
    }
    _checkTrash();
  }

  /// Select [paths] in every view showing [dir].
  void _selectIn(String dir, Iterable<String> paths, {bool rename = false}) {
    if (dir == desktop.path) desktop.selectPaths(paths, rename: rename);
    for (final s in _states.values) {
      if (s.path == dir && !s.isSearching) s.selectPaths(paths, rename: rename);
    }
  }

  void _push(_Undo u) {
    _undo.add(u);
    if (_undo.length > 50) _undo.removeAt(0);
    _redo.clear();
  }

  Future<void> undo() async {
    if (_undo.isEmpty) return;
    final u = _undo.removeLast();
    await _run('Undo ${u.label}', u.undo);
    _redo.add(u);
  }

  Future<void> redo() async {
    if (_redo.isEmpty) return;
    final u = _redo.removeLast();
    await _run('Redo ${u.label}', u.redo);
    _undo.add(u);
  }

  // ── file operations ──────────────────────────────────────────────────────

  Future<void> newFolder([String? dir]) async {
    final where = dir ?? _targetDir;
    if (inTrash(where)) return;
    await _guard(() async {
      var path = await ops.newFolder(where);
      _selectIn(where, [path], rename: true);
      _push(_Undo('New Folder', () async {
        // Undo removes it only while it is still empty.
        final d = Directory(path);
        if (await d.exists() && await d.list().isEmpty) await d.delete();
      }, () async {
        path = await ops.newFolder(where, name: FileOps.nameOf(path));
      }));
    });
    _refreshAll();
  }

  Future<void> newDocument([String? dir]) async {
    final where = dir ?? _targetDir;
    if (inTrash(where)) return;
    await _guard(() async {
      final path = await ops.newFile(where);
      _selectIn(where, [path], rename: true);
      _push(_Undo('New Document', () async {
        final f = File(path);
        if (await f.exists() && await f.length() == 0) await f.delete();
      }, () async {
        await ops.newFile(where, name: FileOps.nameOf(path));
      }));
    });
    _refreshAll();
  }

  /// Commits an in-place rename. Returns false (keeping the editor open)
  /// when the name is not allowed.
  Future<bool> rename(FileEntry e, String newName) async {
    final name = newName.trim();
    if (name == e.name || name.isEmpty) return true;
    try {
      final dest = await ops.rename(e.path, name);
      final dir = files.parentOf(e.path);
      _selectIn(dir, [dest]);
      _push(_Undo('Rename', () async {
        await ops.rename(dest, e.name);
      }, () async {
        await ops.rename(e.path, name);
      }));
      _refreshAll();
      return true;
    } on FileOpException catch (err) {
      await alert(err.message);
      return false;
    }
  }

  Future<void> moveToTrash(List<FileEntry> entries) async {
    final paths = [for (final e in entries) if (!inTrash(e.path)) e.path];
    if (paths.isEmpty) return;
    await _run('Moving ${_count(paths)} to the Trash', () async {
      var records = await ops.trash(paths);
      if (records.isEmpty) return;
      _push(_Undo('Move to Trash', () async {
        final back = await ops.putBack(records);
        if (back.isNotEmpty) _selectIn(files.parentOf(back.first.to), back.map((t) => t.to));
      }, () async {
        records = await ops.trash([for (final r in records) r.original]);
      }));
    }, total: paths.length);
  }

  Future<void> putBack(List<FileEntry> entries) async {
    await _run('Putting back ${_count(entries.map((e) => e.path).toList())}', () async {
      final records = <TrashRecord>[];
      for (final e in entries) {
        final r = await ops.trashRecordOf(e.path);
        if (r != null) records.add(r);
      }
      if (records.length < entries.length) {
        await alert('Some items can’t be put back.', 'Their original location isn’t known.');
      }
      var moved = await ops.putBack(records);
      _push(_Undo('Put Back', () async {
        await ops.trash([for (final t in moved) t.to]);
      }, () async {
        final again = <TrashRecord>[];
        for (final t in moved) {
          final r = await ops.trashRecordOf(t.from);
          if (r != null) again.add(r);
        }
        moved = await ops.putBack(again);
      }));
    });
  }

  Future<void> deleteImmediately(List<FileEntry> entries) async {
    if (entries.isEmpty) return;
    final what = entries.length == 1 ? '“${entries.single.displayName}”' : 'these ${entries.length} items';
    final (b, _) = await ask(FinderDialog(
      title: 'Are you sure you want to delete $what?',
      message: 'This item will be deleted immediately. You can’t undo this action.',
      buttons: const ['Cancel', 'Delete'],
      cancelButton: 0,
      defaultButton: 1,
      icon: 'user-trash-full',
    ));
    if (b != 1) return;
    await _run('Deleting ${_count(entries.map((e) => e.path).toList())}', () => ops.deleteForever([for (final e in entries) e.path]));
  }

  Future<void> emptyTrash() async {
    if (ops.trashIsEmpty()) return;
    final (b, _) = await ask(FinderDialog(
      title: 'Are you sure you want to permanently erase the items in the Trash?',
      message: 'You can’t undo this action.',
      buttons: const ['Cancel', 'Empty Trash'],
      cancelButton: 0,
      defaultButton: 1,
      icon: 'user-trash-full',
    ));
    if (b != 1) return;
    await _run('Emptying the Trash', ops.emptyTrash);
  }

  Future<void> duplicate(List<FileEntry> entries) async {
    if (entries.isEmpty || entries.any((e) => inTrash(e.path))) return;
    await _run('Duplicating ${_count(entries.map((e) => e.path).toList())}', () async {
      var made = await ops.duplicate([for (final e in entries) e.path]);
      _selectIn(files.parentOf(entries.first.path), made.map((t) => t.to));
      _push(_Undo('Duplicate', () async {
        await ops.trash([for (final t in made) t.to]);
      }, () async {
        made = await ops.duplicate([for (final t in made) t.from]);
      }));
    });
  }

  Future<void> makeAlias(List<FileEntry> entries) async {
    await _guard(() async {
      final made = <String>[];
      for (final e in entries) {
        final dir = files.parentOf(e.path);
        final link = FileOps.join(dir, FileOps.uniqueName(dir, '${e.name} alias', isDir: e.isDir));
        await Link(link).create(e.path);
        made.add(link);
      }
      if (made.isEmpty) return;
      _selectIn(files.parentOf(entries.first.path), made);
      _push(_Undo('Make Alias', () async {
        for (final m in made) {
          await Link(m).delete();
        }
      }, () async {
        for (var i = 0; i < made.length; i++) {
          await Link(made[i]).create(entries[i].path);
        }
      }));
    });
    _refreshAll();
  }

  Future<void> compress(List<FileEntry> entries) async {
    if (entries.isEmpty) return;
    await _run('Compressing ${_count(entries.map((e) => e.path).toList())}', () async {
      final zip = await ops.compress([for (final e in entries) e.path]);
      _selectIn(files.parentOf(zip), [zip]);
      _push(_Undo('Compress', () async {
        await ops.trash([zip]);
      }, () async {
        await ops.compress([for (final e in entries) e.path]);
      }));
    });
  }

  /// Drops [paths] into [destDir]: a move, or a copy with [copy] (⌥ held).
  Future<void> drop(List<String> paths, String destDir, {bool copy = false}) async {
    if (isTrash(destDir)) return moveToTrash([for (final p in paths) FileEntry(path: p, name: files.nameOf(p), isDir: false)]);
    var sources = [for (final p in paths) if (files.parentOf(p) != destDir || copy) p];
    if (destDir == pathOf(Place.applications) && (pods?.available ?? false)) {
      // Dragging an app to Applications installs it, as from a .dmg.
      final images = [for (final p in sources) if (_isImage(p)) p];
      sources = [for (final p in sources) if (!_isImage(p)) p];
      if (images.isNotEmpty) await installApps(images);
    }
    if (sources.isEmpty) return;
    copy ? await _copy(sources, destDir) : await _move(sources, destDir);
  }

  Future<void> _copy(List<String> sources, String destDir) async {
    await _run('Copying ${_count(sources)} to “${titleFor(destDir)}”', () async {
      // Into the folder they are already in: "name copy", no question.
      final here = [for (final p in sources) if (files.parentOf(p) == destDir) p];
      final there = [for (final p in sources) if (files.parentOf(p) != destDir) p];
      var made = [
        if (here.isNotEmpty) ...await ops.duplicate(here),
        ...await ops.copy(there, destDir, onConflict: (n, d, isDir) => _conflict(n, d, isDir, false), progress: _progressed),
      ];
      if (made.isEmpty) return;
      _selectIn(destDir, made.map((t) => t.to));
      _push(_Undo('Copy', () async {
        await ops.trash([for (final t in made) t.to]);
      }, () async {
        made = await ops.copy([for (final t in made) t.from], destDir);
      }));
    }, total: sources.length);
  }

  Future<void> _move(List<String> sources, String destDir) async {
    await _run('Moving ${_count(sources)} to “${titleFor(destDir)}”', () async {
      var moved = await ops.move(sources, destDir,
          onConflict: (n, d, isDir) => _conflict(n, d, isDir, true), progress: _progressed);
      if (moved.isEmpty) return;
      _selectIn(destDir, moved.map((t) => t.to));
      _push(_Undo('Move', () async {
        for (final t in moved) {
          await ops.move([t.to], files.parentOf(t.from));
          final back = FileOps.join(files.parentOf(t.from), files.nameOf(t.to));
          if (back != t.from && !File(t.from).existsSync() && !Directory(t.from).existsSync()) {
            await ops.rename(back, files.nameOf(t.from));
          }
        }
      }, () async {
        moved = await ops.move([for (final t in moved) t.from], destDir);
      }));
    }, total: sources.length);
  }

  // ── clipboard ────────────────────────────────────────────────────────────

  void copyItems(List<FileEntry> entries, {bool cut = false}) {
    if (entries.isEmpty) return;
    _clipboard = [for (final e in entries) e.path];
    _clipboardCut = cut;
    Clipboard.setData(ClipboardData(text: _clipboard.join('\n')));
    notifyListeners();
  }

  /// ⌘V (or ⌥⌘V to move). Also takes absolute paths / file:// URIs from
  /// the system clipboard.
  Future<void> paste([String? dir, bool move = false]) async {
    final where = dir ?? _targetDir;
    if (inTrash(where)) return;
    var items = _clipboard;
    if (items.isEmpty) {
      final text = (await Clipboard.getData('text/plain'))?.text ?? '';
      items = [
        for (final l in text.split('\n'))
          if (l.trim().startsWith('/') || l.trim().startsWith('file://'))
            l.trim().startsWith('file://') ? Uri.parse(l.trim()).toFilePath() : l.trim(),
      ].where((p) => FileSystemEntity.typeSync(p) != FileSystemEntityType.notFound).toList();
    }
    if (items.isEmpty) return;
    if (move || _clipboardCut) {
      await _move(items, where);
      _clipboard = const [];
      _clipboardCut = false;
    } else {
      await _copy(items, where);
    }
  }

  void copyPathnames(List<FileEntry> entries) {
    if (entries.isEmpty) return;
    Clipboard.setData(ClipboardData(text: entries.map((e) => e.path).join('\n')));
  }

  // ── Get Info ─────────────────────────────────────────────────────────────

  /// Get Info for something named from outside.
  Future<void> showInfoOf(String path) async {
    final e = await files.stat(path);
    if (e != null) await showInfo(e);
  }

  Future<void> showInfo(FileEntry e) async {
    final info = InfoState(e);
    _info = info;
    notifyListeners();
    try {
      final st = await FileStat.stat(e.path);
      info.permissions = st.modeString();
      info.accessed = st.accessed;
      if (!e.isDir) {
        info.mime = apps.mimeTypeOf(e.path);
        info.apps = apps.appsFor(info.mime!);
        info.openWith = info.apps.isEmpty ? null : info.apps.first;
      }
      if (_info == info) notifyListeners();
      info.totalSize = await FileOps.sizeOf(e.path);
      if (e.isDir) {
        var n = 0;
        try {
          await for (final _ in Directory(e.path).list(recursive: true, followLinks: false)) {
            n++;
          }
        } catch (_) {}
        info.itemCount = n;
      }
    } catch (_) {}
    if (_info == info) notifyListeners();
  }

  void closeInfo() {
    if (_info == null) return;
    _info = null;
    notifyListeners();
  }

  /// Get Info → Open with → Change All…
  Future<void> setDefaultApp(InfoState info, DesktopApp app) async {
    final mime = info.mime;
    if (mime == null) return;
    await _guard(() => apps.setDefault(mime, app));
    info.openWith = app;
    notifyListeners();
  }

  // ── Trash watching ───────────────────────────────────────────────────────

  void _watchTrash() {
    _checkTrash();
    try {
      final dir = Directory(ops.trashFiles);
      if (!dir.existsSync()) dir.createSync(recursive: true);
      _trashWatch = dir.watch().listen((_) => _checkTrash(), onError: (Object _) {});
    } catch (_) {}
  }

  void _checkTrash() => trashFull.value = !ops.trashIsEmpty();

  String _count(List<String> paths) => paths.length == 1 ? '“${files.nameOf(paths.single)}”' : '${paths.length} items';

  // ── menus ────────────────────────────────────────────────────────────────

  bool handleMenu(String id) {
    final s = activeWindow;
    final sel = selectionOf(s);
    switch (id) {
      case 'new_window':
        openPlace(Place.home);
      case 'new_folder':
        newFolder();
      case 'new_document':
        newDocument();
      case 'open':
        _openSelection(s);
      case 'quick_look':
        _quickLookSelection(s);
      case 'get_info':
        if (sel.isNotEmpty) {
          showInfo(sel.first);
        } else {
          files.stat(_targetDir).then((e) => e == null ? null : showInfo(e));
        }
      case 'rename':
        if (sel.length == 1) s != null ? s.startRename(sel.single) : desktop.startRename(sel.single);
      case 'duplicate':
        duplicate(sel);
      case 'make_alias':
        makeAlias(sel);
      case 'compress':
        compress(sel);
      case 'move_to_trash':
        moveToTrash(sel);
      case 'put_back':
        putBack(sel);
      case 'delete_immediately':
        deleteImmediately(sel);
      case 'empty_trash':
        emptyTrash();
      case 'find':
        s?.search(s.searchQuery); // the view focuses its search field
        _findRequested = true;
        notifyListeners();
      case 'undo':
        undo();
      case 'redo':
        redo();
      case 'cut':
        copyItems(sel, cut: true);
      case 'copy':
        copyItems(sel);
      case 'paste':
        paste();
      case 'move_here':
        paste(null, true);
      case 'copy_path':
        copyPathnames(sel);
      case 'select_all':
        if (s != null) {
          s.selectAll();
        } else {
          desktop.select(desktop.entries);
        }
      case 'show_hidden':
        s?.toggleHidden();
      case 'go_back':
        s?.goBack();
      case 'go_forward':
        s?.goForward();
      case 'go_enclosing':
        s?.goUp();
      case 'go_recents' || 'go_home':
        _goPlace(s, Place.home);
      case 'go_documents':
        _goPlace(s, Place.documents);
      case 'go_desktop':
        _goPlace(s, Place.desktop);
      case 'go_downloads':
        _goPlace(s, Place.downloads);
      case 'go_applications':
        _goPlace(s, Place.applications);
      case 'go_computer':
        _goPlace(s, Place.computer);
      case 'go_trash':
        _goPlace(s, Place.trash);
      case 'open_terminal':
        openTerminal(_targetDir);
      case 'view_icons':
        s?.setMode(FinderViewMode.icons);
      case 'view_list':
        s?.setMode(FinderViewMode.list);
      case 'view_columns':
        s?.setMode(FinderViewMode.columns);
      case 'view_gallery':
        s?.setMode(FinderViewMode.gallery);
      case 'sort_name':
        s?.setSort(FinderSort.name);
      case 'sort_kind':
        s?.setSort(FinderSort.kind);
      case 'sort_modified':
        s?.setSort(FinderSort.modified);
      case 'sort_size':
        s?.setSort(FinderSort.size);
      case 'clean_up':
        if (s == null) desktop.cleanUp();
      case 'toggle_sidebar':
        s?.toggleSidebar();
      default:
        return false; // close_window, minimize, zoom… → the shell
    }
    return true;
  }

  /// Set by ⌘F; the focused window's search field takes it.
  bool _findRequested = false;
  bool takeFindRequest() {
    final r = _findRequested;
    _findRequested = false;
    return r;
  }

  void _goPlace(FinderWindowState? s, Place p) => s != null ? s.go(pathOf(p)) : openPlace(p);

  void _openSelection(FinderWindowState? s) {
    final sel = selectionOf(s);
    if (sel.length == 1) {
      openEntry(sel.single, from: s, siblings: s?.entries ?? desktop.entries);
    } else {
      for (final e in sel) {
        e.isDir ? openFolder(e.path) : openEntry(e);
      }
    }
  }

  void _quickLookSelection(FinderWindowState? s) {
    final sel = selectionOf(s);
    if (sel.isEmpty) return;
    if (sel.length == 1) {
      final all = s?.mode == FinderViewMode.columns ? sel : (s?.entries ?? desktop.entries);
      showQuickLook(all, all.indexOf(sel.single));
    } else {
      showQuickLook(sel);
    }
  }

  /// Context menu of [sel] (items) or of a folder background ([sel] empty)
  /// in [dir].
  List<MenuEntry> contextMenu(List<FileEntry> sel, String dir, {bool onDesktop = false}) {
    if (sel.isEmpty) {
      final trash = isTrash(dir);
      return [
        if (trash)
          MenuAction('empty_trash', 'Empty Trash', enabled: trashFull.value)
        else ...[
          const MenuAction('new_folder', 'New Folder'),
          const MenuAction('new_document', 'New Document'),
        ],
        const MenuDivider(),
        MenuAction('get_info', 'Get Info'),
        if (!trash) ...[
          const MenuDivider(),
          MenuAction('paste', 'Paste${_clipboard.length > 1 ? ' ${_clipboard.length} Items' : _clipboard.length == 1 ? ' Item' : ''}', enabled: canPaste),
        ],
        const MenuDivider(),
        if (onDesktop) ...[
          const MenuAction('show_desktop', 'Show Desktop in Finder'),
          const MenuAction('clean_up', 'Clean Up'),
        ] else ...[
          const MenuAction('show_hidden', 'Show Hidden Files', shortcut: '⇧⌘.'),
        ],
        const MenuAction('open_terminal', 'Open in Terminal'),
      ];
    }
    final n = sel.length;
    final items = n == 1 ? '“${sel.single.displayName}”' : '$n Items';
    if (sel.every((e) => inTrash(e.path))) {
      return [
        const MenuAction('put_back', 'Put Back'),
        const MenuAction('delete_immediately', 'Delete Immediately…'),
        const MenuDivider(),
        const MenuAction('get_info', 'Get Info'),
        const MenuAction('quick_look', 'Quick Look'),
        const MenuDivider(),
        const MenuAction('copy', 'Copy'),
      ];
    }
    final withApps = appsForEntries(sel).take(8).toList();
    return [
      const MenuAction('open', 'Open'),
      if (withApps.isNotEmpty) const MenuAction('open_with', 'Open With…'),
      const MenuDivider(),
      if (n == 1 && pods?.appAt(sel.single.path) != null)
        const MenuAction('uninstall', 'Uninstall…')
      else if (sel.every((e) => e.kind == FileKind.appImage) && (pods?.available ?? false))
        const MenuAction('install', 'Install in Applications'),
      const MenuAction('move_to_trash', 'Move to Trash', shortcut: '⌘⌫'),
      const MenuDivider(),
      const MenuAction('get_info', 'Get Info', shortcut: '⌘I'),
      MenuAction('rename', 'Rename', enabled: n == 1),
      MenuAction('compress', 'Compress $items'),
      const MenuAction('duplicate', 'Duplicate', shortcut: '⌘D'),
      const MenuAction('make_alias', 'Make Alias'),
      MenuAction('quick_look', 'Quick Look', shortcut: '⌘Y'),
      const MenuDivider(),
      MenuAction('copy', 'Copy${n == 1 ? '' : ' $n Items'}', shortcut: '⌘C'),
      const MenuAction('cut', 'Cut', shortcut: '⌘X'),
      const MenuAction('copy_path', 'Copy as Pathname', shortcut: '⌥⌘C'),
      if (n == 1 && sel.single.isDir) ...[
        const MenuDivider(),
        const MenuAction('open_terminal_here', 'New Terminal at Folder'),
      ],
    ];
  }

  /// Runs a context-menu action that needs no extra UI.
  void contextAction(String id, List<FileEntry> sel, String dir, {FinderWindowState? window}) {
    switch (id) {
      case 'new_folder':
        newFolder(dir);
      case 'new_document':
        newDocument(dir);
      case 'paste':
        paste(dir);
      case 'get_info':
        if (sel.isNotEmpty) {
          showInfo(sel.first);
        } else {
          files.stat(dir).then((e) => e == null ? null : showInfo(e));
        }
      case 'open':
        if (sel.length == 1) {
          openEntry(sel.single, from: window, siblings: window?.entries ?? desktop.entries);
        } else {
          for (final e in sel) {
            e.isDir ? openFolder(e.path) : openEntry(e);
          }
        }
      case 'rename':
        if (sel.length == 1) window != null ? window.startRename(sel.single) : desktop.startRename(sel.single);
      case 'quick_look':
        showQuickLook(sel);
      case 'show_desktop':
        openPlace(Place.desktop);
      case 'clean_up':
        desktop.cleanUp();
      case 'show_hidden':
        window?.toggleHidden();
      case 'open_terminal':
        openTerminal(dir);
      case 'open_terminal_here':
        openTerminal(sel.single.path);
      case 'empty_trash':
        emptyTrash();
      case 'install':
        installApps([for (final e in sel) e.path]);
      case 'uninstall':
        final app = pods?.appAt(sel.single.path);
        if (app != null) uninstallApp(app);
      case 'move_to_trash':
        moveToTrash(sel);
      case 'put_back':
        putBack(sel);
      case 'delete_immediately':
        deleteImmediately(sel);
      case 'compress':
        compress(sel);
      case 'duplicate':
        duplicate(sel);
      case 'make_alias':
        makeAlias(sel);
      case 'copy':
        copyItems(sel);
      case 'cut':
        copyItems(sel, cut: true);
      case 'copy_path':
        copyPathnames(sel);
    }
  }

  // ── keyboard ─────────────────────────────────────────────────────────────

  /// Whether a text field (rename, search) has the keyboard.
  static bool get textInputActive {
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (ctx == null) return false;
    return ctx.widget is EditableText || ctx.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  /// Finder keys while Finder (a window or the desktop) is focused.
  /// ⌘ is Ctrl or Super on Linux. Returns true when handled.
  bool handleKey(KeyEvent event) {
    if (event is KeyUpEvent) return false;
    if (dialog != null) return _dialogKey(event);
    if (textInputActive) return false;
    final key = event.logicalKey;
    final kb = HardwareKeyboard.instance;
    final cmd = kb.isControlPressed || kb.isMetaPressed;
    final shift = kb.isShiftPressed;
    final alt = kb.isAltPressed;

    if (_info != null && (key == LogicalKeyboardKey.escape || (cmd && key == LogicalKeyboardKey.keyW))) {
      closeInfo();
      return true;
    }

    final q = _quickLook;
    if (q != null) {
      if (key == LogicalKeyboardKey.space || key == LogicalKeyboardKey.escape) {
        if (event is KeyDownEvent) closeQuickLook();
        return true;
      }
      if (key == LogicalKeyboardKey.arrowRight || key == LogicalKeyboardKey.arrowDown) {
        stepQuickLook(1);
        _followQuickLook();
        return true;
      }
      if (key == LogicalKeyboardKey.arrowLeft || key == LogicalKeyboardKey.arrowUp) {
        stepQuickLook(-1);
        _followQuickLook();
        return true;
      }
    }

    if (shell.focusedAppId != finderAppId || shell.exposeActive) return false;
    final s = activeWindow;
    final onDesktop = s == null;
    final down = event is KeyDownEvent;
    bool menu(String id) {
      if (down) handleMenu(id);
      return true;
    }

    if (key == LogicalKeyboardKey.space && !cmd) {
      if (down) _quickLookSelection(s);
      return true;
    }
    final backspace = key == LogicalKeyboardKey.backspace;
    final delete = key == LogicalKeyboardKey.delete;
    if (cmd && shift && backspace) return menu('empty_trash');
    if (cmd && alt && backspace) return menu('delete_immediately');
    if ((cmd && backspace) || (delete && !shift)) {
      final sel = selectionOf(s);
      if (sel.isNotEmpty && sel.every((e) => inTrash(e.path))) return menu('delete_immediately');
      return menu('move_to_trash');
    }
    if (delete && shift) return menu('delete_immediately');
    if (key == LogicalKeyboardKey.f2) return menu('rename');

    // ⌘↑ / ⌘↓ / ⌘[ ⌘]: Alt also plays ⌘ for arrows (Ctrl + arrows belong
    // to Spaces / Mission Control).
    if (alt || kb.isMetaPressed) {
      if (key == LogicalKeyboardKey.arrowUp && s != null) {
        if (down) s.goUp();
        return true;
      }
      if (key == LogicalKeyboardKey.arrowDown) return menu('open');
      if (key == LogicalKeyboardKey.arrowLeft) return menu('go_back');
      if (key == LogicalKeyboardKey.arrowRight) return menu('go_forward');
    }
    if (cmd) {
      if (shift) {
        if (key == LogicalKeyboardKey.keyN) return menu('new_folder');
        if (key == LogicalKeyboardKey.keyZ) return menu('redo');
        if (key == LogicalKeyboardKey.period) return menu('show_hidden');
        if (key == LogicalKeyboardKey.keyH) return menu('go_home');
        if (key == LogicalKeyboardKey.keyO) return menu('go_documents');
        if (key == LogicalKeyboardKey.keyA) return menu('go_applications');
        if (key == LogicalKeyboardKey.keyC) return menu('go_computer');
        if (key == LogicalKeyboardKey.keyL) return menu('go_downloads');
        if (key == LogicalKeyboardKey.keyG) return false;
        return false;
      }
      if (alt && key == LogicalKeyboardKey.keyC) return menu('copy_path');
      if (alt && key == LogicalKeyboardKey.keyV) return menu('move_here');
      if (key == LogicalKeyboardKey.bracketLeft) return menu('go_back');
      if (key == LogicalKeyboardKey.bracketRight) return menu('go_forward');
      if (key == LogicalKeyboardKey.digit1) return menu('view_icons');
      if (key == LogicalKeyboardKey.digit2) return menu('view_list');
      if (key == LogicalKeyboardKey.digit3) return menu('view_columns');
      if (key == LogicalKeyboardKey.digit4) return menu('view_gallery');
      if (key == LogicalKeyboardKey.keyN) return menu('new_window');
      if (key == LogicalKeyboardKey.keyO) return menu('open');
      if (key == LogicalKeyboardKey.keyY) return menu('quick_look');
      if (key == LogicalKeyboardKey.keyI) return menu('get_info');
      if (key == LogicalKeyboardKey.keyD) return menu('duplicate');
      if (key == LogicalKeyboardKey.keyA) return menu('select_all');
      if (key == LogicalKeyboardKey.keyC) return menu('copy');
      if (key == LogicalKeyboardKey.keyX) return menu('cut');
      if (key == LogicalKeyboardKey.keyV) return menu('paste');
      if (key == LogicalKeyboardKey.keyZ) return menu('undo');
      if (key == LogicalKeyboardKey.keyF) return menu('find');
      if (key == LogicalKeyboardKey.keyW && s != null) {
        final w = shell.topWindowOf(finderAppId);
        if (w != null && down) shell.closeWindow(w.id);
        return true;
      }
      return false;
    }
    if (key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter) {
      // Return renames, like in Finder (⌘O / ⌘↓ / double-click open).
      return menu('rename');
    }
    final dx = key == LogicalKeyboardKey.arrowRight ? 1 : (key == LogicalKeyboardKey.arrowLeft ? -1 : 0);
    final dy = key == LogicalKeyboardKey.arrowDown ? 1 : (key == LogicalKeyboardKey.arrowUp ? -1 : 0);
    if (dx != 0 || dy != 0) {
      if (onDesktop) {
        desktop.step(dx + dy);
        return true;
      }
      return s.arrow(dx: dx, dy: dy);
    }
    if (key == LogicalKeyboardKey.escape && s != null) {
      if (s.isSearching) {
        s.search('');
        return true;
      }
      if (s.selection.paths.isNotEmpty) {
        s.clearSelection();
        return true;
      }
    }
    // Type-to-select: jump to the first item starting with the letter.
    final ch = event.character;
    if (!alt && ch != null && ch.length == 1 && RegExp(r'[\w\d]').hasMatch(ch)) {
      _typeSelect(s, ch.toLowerCase(), event.timeStamp);
      return true;
    }
    return false;
  }

  String _typed = '';
  Duration _typedAt = Duration.zero;

  void _typeSelect(FinderWindowState? s, String ch, Duration at) {
    _typed = at - _typedAt < const Duration(milliseconds: 900) ? '$_typed$ch' : ch;
    _typedAt = at;
    final list = s?.entries ?? desktop.entries;
    for (final e in list) {
      if (e.displayName.toLowerCase().startsWith(_typed)) {
        if (s != null) {
          s.selectOnly(e);
        } else {
          desktop.select([e]);
        }
        return;
      }
    }
  }

  bool _dialogKey(KeyEvent event) {
    final d = dialog!;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape && d.cancelButton != null) {
      d.answer(d.cancelButton!);
    } else if ((key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter) && d.defaultButton != null) {
      d.answer(d.defaultButton!);
    }
    return true; // modal
  }

  /// Keep the window's selection on the item Quick Look shows.
  void _followQuickLook() {
    final q = _quickLook;
    if (q == null) return;
    final s = activeWindow;
    if (s != null && s.mode != FinderViewMode.columns) {
      if (s.entries.contains(q.current)) s.selectOnly(q.current);
    } else if (s == null && desktop.entries.contains(q.current)) {
      desktop.select([q.current]);
    }
  }

  @override
  void dispose() {
    _podEvents?.cancel();
    pods?.removeListener(_onPods);
    shell
      ..unregisterMenuHandler(finderAppId)
      ..removeListener(_onShell);
    for (final s in _states.values) {
      s.dispose();
    }
    _trashWatch?.cancel();
    desktop.dispose();
    trashFull.dispose();
    super.dispose();
  }
}
