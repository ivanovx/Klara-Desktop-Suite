import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:klara_core/klara_core.dart';

import 'finder_state.dart';

/// What Quick Look is showing.
class QuickLookState {
  QuickLookState(this.items, this.index);

  final List<FileEntry> items;
  int index;

  FileEntry get current => items[index];
}

/// The live desktop: contents of the Desktop folder, icon positions and
/// selection.
class DesktopModel extends ChangeNotifier {
  DesktopModel(this.files) {
    path = files.pathOf(Place.desktop);
    reload();
    _watch = files.watch(path).listen((_) {
      _debounce?.cancel();
      _debounce = Timer(const Duration(milliseconds: 250), reload);
    });
  }

  final FileProvider files;
  late final String path;
  List<FileEntry> entries = const [];
  final Selection selection = Selection();

  /// Positions the user dragged icons to (top-left of the cell), by path.
  final Map<String, Offset> positions = {};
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
class FinderService extends ChangeNotifier {
  FinderService({required this.shell, required this.files}) : desktop = DesktopModel(files) {
    shell.registerMenuHandler(finderAppId, handleMenu);
    shell.addListener(_onShell);
  }

  final ShellController shell;
  final FileProvider files;
  final DesktopModel desktop;
  final Map<int, FinderWindowState> _states = {};

  QuickLookState? _quickLook;
  QuickLookState? get quickLook => _quickLook;

  /// The desktop (not a Finder window) is the keyboard target: set by a
  /// click on the desktop, cleared when any window gets focus.
  bool _desktopActive = false;
  bool get desktopActive => _desktopActive;

  /// State of Finder window [windowId]; windows the service did not open
  /// itself (e.g. activating Finder with no window) start at Home.
  FinderWindowState stateFor(int windowId) => _states.putIfAbsent(windowId, () => _create(windowId, files.pathOf(Place.home)));

  FinderWindowState _create(int windowId, String path) {
    final s = FinderWindowState(files, path);
    s.addListener(() => shell.setWindowTitle(windowId, titleFor(s.path)));
    return s;
  }

  /// Window title / sidebar label of a folder.
  String titleFor(String path) => placeFor(path) != null ? placeLabel(placeFor(path)!) : files.nameOf(path);

  Place? placeFor(String path) {
    for (final p in Place.values) {
      if (files.pathOf(p) == path) return p;
    }
    return null;
  }

  /// Open [path] in a new Finder window on the current Space.
  int openFolder(String path) {
    final id = shell.openWindow(finderAppId, title: titleFor(path));
    _states[id]?.dispose();
    _states[id] = _create(id, path);
    _desktopActive = false;
    notifyListeners();
    return id;
  }

  int openPlace(Place place) => openFolder(files.pathOf(place));

  /// Double-click / ⌘O on [e]: folders open (in [from] if given), files
  /// show Quick Look — apps that open documents arrive with the compositor.
  void openEntry(FileEntry e, {FinderWindowState? from, List<FileEntry>? siblings}) {
    if (e.isDir) {
      from != null ? from.go(e.path) : openFolder(e.path);
      return;
    }
    final list = siblings ?? [e];
    showQuickLook(list, list.indexOf(e).clamp(0, list.length - 1));
  }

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
    // Forget closed windows.
    final alive = {for (final w in shell.windows) w.id};
    for (final id in _states.keys.where((id) => !alive.contains(id)).toList()) {
      _states.remove(id)?.dispose();
    }
    // Any focused window (or another app) takes the keyboard from the desktop.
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

  // ── menus ────────────────────────────────────────────────────────────────

  bool handleMenu(String id) {
    final s = activeWindow;
    switch (id) {
      case 'new_window':
        openPlace(Place.home);
      case 'open':
        _openSelection(s);
      case 'quick_look':
        _quickLookSelection(s);
      case 'go_back':
        s?.goBack();
      case 'go_forward':
        s?.goForward();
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
      case 'view_icons':
        s?.setMode(FinderViewMode.icons);
      case 'view_list':
        s?.setMode(FinderViewMode.list);
      case 'view_columns':
        s?.setMode(FinderViewMode.columns);
      case 'view_gallery':
        s?.setMode(FinderViewMode.gallery);
      case 'toggle_sidebar':
        s?.toggleSidebar();
      case 'select_all':
        if (s != null) {
          s.selectAll();
        } else {
          desktop.select(desktop.entries);
        }
      default:
        return false; // close_window, minimize, zoom… → the shell
    }
    return true;
  }

  void _goPlace(FinderWindowState? s, Place p) => s != null ? s.go(files.pathOf(p)) : openPlace(p);

  List<FileEntry> _selection(FinderWindowState? s) => s?.selectedEntries ?? desktop.selectedEntries;

  void _openSelection(FinderWindowState? s) {
    final sel = _selection(s);
    if (sel.length == 1) {
      openEntry(sel.single, from: s, siblings: s?.entries ?? desktop.entries);
    } else {
      for (final e in sel.where((e) => e.isDir)) {
        openFolder(e.path);
      }
    }
  }

  void _quickLookSelection(FinderWindowState? s) {
    final sel = _selection(s);
    if (sel.isEmpty) return;
    if (sel.length == 1) {
      final all = s?.mode == FinderViewMode.columns ? sel : (s?.entries ?? desktop.entries);
      showQuickLook(all, all.indexOf(sel.single));
    } else {
      showQuickLook(sel);
    }
  }

  // ── keyboard ─────────────────────────────────────────────────────────────

  /// Finder keys while Finder (a window or the desktop) is focused.
  /// ⌘ is Ctrl (letters, digits, brackets) or Alt (arrows) on a
  /// development host. Returns true when handled.
  bool handleKey(KeyEvent event) {
    if (event is KeyUpEvent) return false;
    final key = event.logicalKey;
    final kb = HardwareKeyboard.instance;
    final cmd = kb.isControlPressed || kb.isMetaPressed;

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

    if (key == LogicalKeyboardKey.space && !cmd) {
      if (event is KeyDownEvent) _quickLookSelection(s);
      return true;
    }
    // ⌘↑ / ⌘↓ / ⌘[ ⌘]: on a development host Alt plays ⌘ for arrows
    // (Ctrl + arrows belong to Spaces / Mission Control).
    final nav = kb.isAltPressed || kb.isMetaPressed;
    if (nav) {
      if (key == LogicalKeyboardKey.arrowUp && s != null) {
        s.goUp();
        return true;
      }
      if (key == LogicalKeyboardKey.arrowDown) {
        _openSelection(s);
        return true;
      }
      if (key == LogicalKeyboardKey.arrowLeft) return handleMenu('go_back');
      if (key == LogicalKeyboardKey.arrowRight) return handleMenu('go_forward');
    }
    if (cmd) {
      if (key == LogicalKeyboardKey.bracketLeft) return handleMenu('go_back');
      if (key == LogicalKeyboardKey.bracketRight) return handleMenu('go_forward');
      if (key == LogicalKeyboardKey.digit1) return handleMenu('view_icons');
      if (key == LogicalKeyboardKey.digit2) return handleMenu('view_list');
      if (key == LogicalKeyboardKey.digit3) return handleMenu('view_columns');
      if (key == LogicalKeyboardKey.digit4) return handleMenu('view_gallery');
      if (key == LogicalKeyboardKey.keyN && !kb.isShiftPressed) return handleMenu('new_window');
      if (key == LogicalKeyboardKey.keyO) return handleMenu('open');
      if (key == LogicalKeyboardKey.keyY) return handleMenu('quick_look');
      if (key == LogicalKeyboardKey.keyA) return handleMenu('select_all');
      if (key == LogicalKeyboardKey.keyW && s != null) {
        final w = shell.topWindowOf(finderAppId);
        if (w != null) shell.closeWindow(w.id);
        return true;
      }
      return false;
    }
    if (key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter) {
      _openSelection(s);
      return true;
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
    if (key == LogicalKeyboardKey.escape && s != null && s.selection.paths.isNotEmpty) {
      s.clearSelection();
      return true;
    }
    return false;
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
    shell
      ..unregisterMenuHandler(finderAppId)
      ..removeListener(_onShell);
    for (final s in _states.values) {
      s.dispose();
    }
    desktop.dispose();
    super.dispose();
  }
}
