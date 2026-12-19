import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:klara_core/klara_core.dart';

import 'app.dart';
import 'keys.dart';
import 'link.dart';
import 'profile.dart';
import 'search.dart';
import 'session.dart';

/// A pane or a division of one into two.
sealed class SkalPane {
  Iterable<SkalSession> get sessions;
}

class PaneLeaf extends SkalPane {
  PaneLeaf(this.session);
  final SkalSession session;

  @override
  Iterable<SkalSession> get sessions => [session];
}

class PaneSplit extends SkalPane {
  PaneSplit(this.axis, this.first, this.second);
  final Axis axis;
  SkalPane first, second;

  /// Share of [first].
  double ratio = 0.5;

  @override
  Iterable<SkalSession> get sessions => first.sessions.followedBy(second.sessions);
}

class SkalTab {
  SkalTab(SkalSession session)
      : root = PaneLeaf(session),
        active = session;

  SkalPane root;
  SkalSession active;

  /// Rang while it was not shown.
  bool bell = false;

  void split(Axis axis, SkalSession added) {
    root = _replace(root, active, (leaf) => PaneSplit(axis, leaf, PaneLeaf(added)));
    active = added;
  }

  /// False when nothing is left.
  bool remove(SkalSession s) {
    final order = root.sessions.toList();
    final left = _without(root, s);
    if (left == null) return false;
    root = left;
    if (active == s) {
      final i = order.indexOf(s);
      active = order[i > 0 ? i - 1 : 1];
    }
    return true;
  }

  static SkalPane _replace(SkalPane p, SkalSession at, SkalPane Function(PaneLeaf) by) => switch (p) {
        PaneLeaf() => p.session == at ? by(p) : p,
        PaneSplit() => p
          ..first = _replace(p.first, at, by)
          ..second = _replace(p.second, at, by),
      };

  static SkalPane? _without(SkalPane p, SkalSession s) {
    if (p is PaneLeaf) return p.session == s ? null : p;
    final split = p as PaneSplit;
    final a = _without(split.first, s), b = _without(split.second, s);
    if (a == null || b == null) return a ?? b;
    return split
      ..first = a
      ..second = b;
  }
}

/// “Close? These programs will be terminated.”
class CloseQuestion {
  CloseQuestion(this.programs, this.confirm);
  final List<String> programs;
  final VoidCallback confirm;
}

/// One Skal window.
class SkalWindow extends ChangeNotifier {
  SkalWindow(this.service, this.id, SkalSession first) {
    _adopt(first);
    tabs.add(SkalTab(first));
  }

  final SkalService service;
  final int id;
  final List<SkalTab> tabs = [];
  int _current = 0;

  /// Points added to the font size of the settings.
  double zoom = 0;
  CloseQuestion? question;
  bool settingsOpen = false;
  SkalSearch? search;

  /// The search field, not the terminal, has the keyboard.
  bool searching = false;

  /// The user agreed to lose what runs.
  bool _confirmed = false;
  bool _disposed = false;

  int get current => _current;
  SkalTab get tab => tabs[_current];
  SkalSession get active => tab.active;

  /// A panel in the window has the keyboard.
  bool get modal => question != null || settingsOpen;

  double get fontSize => (service.settings.fontSize + zoom).clamp(SkalSettings.minFont, SkalSettings.maxFont);

  Iterable<SkalSession> get sessions => tabs.expand((t) => t.root.sessions);

  void changed() {
    if (_disposed) return;
    notifyListeners();
    service.shell.setWindowTitle(id, active.windowTitle);
  }

  SkalSession _adopt(SkalSession s) {
    s.addListener(changed);
    s.onBell = () {
      final t = tabs.where((t) => t.root.sessions.contains(s)).firstOrNull;
      if (t == null || t == tab || t.bell) return;
      t.bell = true;
      changed();
    };
    s.onFinished = () => _remove(s);
    return s;
  }

  SkalSession _another() => _adopt(service.newSession(active.directory));

  void newTab([SkalSession? session]) {
    final s = session == null ? _another() : _adopt(session);
    tabs.insert(_current + 1, SkalTab(s));
    select(_current + 1);
  }

  void select(int index) {
    if (index < 0 || index >= tabs.length) return;
    closeSearch();
    _current = index;
    tab.bell = false;
    changed();
  }

  void step(int by) => select((_current + by) % tabs.length);

  void split(Axis axis) {
    closeSearch();
    tab.split(axis, _another());
    changed();
  }

  void activate(SkalSession s) {
    if (tab.active == s || !tab.root.sessions.contains(s)) return;
    closeSearch();
    tab.active = s;
    changed();
  }

  void stepPane(int by) {
    final all = tab.root.sessions.toList();
    activate(all[(all.indexOf(active) + by) % all.length]);
  }

  // ── closing ──────────────────────────────────────────────────────────────

  static List<String> _busy(Iterable<SkalSession> all) => {for (final s in all) ?s.busy}.toList();

  void closePane([SkalSession? session]) {
    final s = session ?? active;
    _ask(_busy([s]), () => _remove(s));
  }

  void closeTab(int index) {
    final t = tabs[index];
    _ask(_busy(t.root.sessions), () {
      for (final s in t.root.sessions.toList()) {
        _remove(s);
      }
    });
  }

  void _ask(List<String> busy, VoidCallback then) {
    if (busy.isEmpty) return then();
    question = CloseQuestion(busy, () {
      question = null;
      then();
      changed();
    });
    changed();
  }

  void dismissQuestion() {
    question = null;
    changed();
  }

  /// Whether the window may close now; if not, it asks and then calls [then].
  bool mayClose(VoidCallback then) {
    if (_confirmed) return true;
    final busy = _busy(sessions);
    if (busy.isEmpty) return true;
    _ask(busy, () {
      _confirmed = true;
      then();
    });
    return false;
  }

  void _remove(SkalSession s) {
    if (_disposed) return;
    final i = tabs.indexWhere((t) => t.root.sessions.contains(s));
    if (i < 0) return;
    if (tabs.length == 1 && tabs[0].root is PaneLeaf) {
      // The picture stays while the window fades out.
      _confirmed = true;
      service.shell.closeWindow(id);
      return;
    }
    if (search?.session == s) closeSearch();
    if (!tabs[i].remove(s)) {
      tabs.removeAt(i);
      if (_current > i || _current >= tabs.length) _current--;
      tab.bell = false;
    }
    changed();
    // Its view goes with the next frame.
    WidgetsBinding.instance.addPostFrameCallback((_) => s.dispose());
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  // ── search ───────────────────────────────────────────────────────────────

  void openSearch() {
    if (modal) return;
    search ??= SkalSearch(active, () => service.settings.profile.theme);
    searching = true;
    changed();
  }

  void closeSearch() {
    final s = search;
    if (s == null) return;
    search = null;
    searching = false;
    s.clear();
    WidgetsBinding.instance.addPostFrameCallback((_) => s.dispose());
    changed();
  }

  // ── actions ──────────────────────────────────────────────────────────────

  Future<void> paste() async {
    final s = active;
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    if (text != null && text.isNotEmpty && !_disposed) s.paste(text);
  }

  void copy() {
    final text = active.selectedText;
    if (text.isNotEmpty) Clipboard.setData(ClipboardData(text: text));
  }

  bool perform(String action) {
    if (modal && !const {'minimize', 'zoom', 'enter_fullscreen', 'close_window', 'quit', 'new_window'}.contains(action)) return true;
    switch (action) {
      case 'new_window':
        service.open(directory: active.directory);
      case 'new_tab':
        newTab();
      case 'split_right':
        split(Axis.horizontal);
      case 'split_down':
        split(Axis.vertical);
      case 'close_pane':
        closePane();
      case 'copy':
        copy();
      case 'paste':
        unawaited(paste());
      case 'select_all':
        active.selectAll();
      case 'clear':
        active.clear();
      case 'find':
        openSearch();
      case 'find_next':
        search == null ? openSearch() : search!.step(-1);
      case 'find_previous':
        search == null ? openSearch() : search!.step(1);
      case 'font_default':
        zoom = 0;
        changed();
      case 'font_bigger':
      case 'font_smaller':
        zoom = (fontSize + (action == 'font_bigger' ? 1 : -1)).clamp(SkalSettings.minFont, SkalSettings.maxFont) - service.settings.fontSize;
        changed();
      case 'next_tab':
        step(1);
      case 'previous_tab':
        step(-1);
      case 'next_pane':
        stepPane(1);
      case 'previous_pane':
        stepPane(-1);
      case 'settings':
        settingsOpen = true;
        changed();
      default:
        final n = action.startsWith('tab_') ? int.tryParse(action.substring(4)) : null;
        if (n == null) return false; // minimize, zoom, quit… are the shell's
        select(n - 1);
    }
    return true;
  }

  void closeSettings() {
    settingsOpen = false;
    changed();
  }

  /// Keys while the terminal has the keyboard.
  KeyEventResult onKey(KeyEvent e) {
    final s = active;
    final action = skalShortcut(e);
    if (action != null) {
      if (e is KeyUpEvent) return KeyEventResult.handled;
      // Holding ⌘W must not close everything.
      if (e is KeyDownEvent || action.startsWith('font_') || action == 'paste') service.act(this, action);
      return KeyEventResult.handled;
    }
    // ⌘ never types.
    if (HardwareKeyboard.instance.isMetaPressed) return KeyEventResult.handled;
    if (e is KeyUpEvent || isModifier(e)) return KeyEventResult.ignored;
    if (s.over) {
      if (e is KeyDownEvent) _remove(s);
      return KeyEventResult.handled;
    }
    if (handleScrollKey(e, s)) return KeyEventResult.handled;
    final bytes = controlText(e);
    if (bytes != null) {
      s.controller.clearSelection();
      s.type(bytes);
      return KeyEventResult.handled;
    }
    if (s.controller.selection != null) s.controller.clearSelection();
    return KeyEventResult.ignored;
  }

  /// Keys while the search field has the keyboard.
  KeyEventResult onSearchKey(KeyEvent e) {
    final action = skalShortcut(e);
    if (action == null || e is! KeyDownEvent || const {'copy', 'paste', 'select_all'}.contains(action)) return KeyEventResult.ignored;
    if (action == 'close_pane') {
      closeSearch();
    } else {
      service.act(this, action);
    }
    return KeyEventResult.handled;
  }

  @override
  void dispose() {
    _disposed = true;
    search?.dispose();
    search = null;
    for (final s in sessions) {
      s.removeListener(changed);
    }
    super.dispose();
  }
}

/// Skal: the windows, their programs and the socket through which the `skal`
/// command opens windows.
class SkalService extends ChangeNotifier {
  SkalService({required this.shell, SkalSettings? settings, this.start}) : settings = settings ?? SkalSettings.ofUser() {
    shell
      ..registerMenuHandler(skalAppId, _onMenu)
      ..registerCloseGuard(skalAppId, _guard)
      ..addListener(_onShell);
    this.settings.addListener(_onSettings);
  }

  final ShellController shell;
  final SkalSettings settings;

  /// Starts the helper; null is the real one.
  final StartLink? start;
  final Map<int, SkalWindow> _windows = {};
  ServerSocket? _server;
  String? _socketPath;

  Iterable<SkalWindow> get windows => _windows.values;

  SkalSession newSession(String? directory) => SkalSession(directory: directory, start: start, scrollback: settings.scrollback);

  /// The state behind a shell window; made when first asked for.
  SkalWindow windowFor(int id) => _windows[id] ??= SkalWindow(this, id, newSession(null));

  /// Opens a window in [directory], or for a program that is already there.
  void open({String? directory, SkalSession? session}) {
    final id = shell.openWindow(skalAppId);
    _windows[id] = SkalWindow(this, id, session ?? newSession(directory));
  }

  SkalWindow? get _top {
    final w = shell.topWindowOf(skalAppId);
    return w == null ? null : windowFor(w.id);
  }

  /// Whether a terminal window is what the user works in.
  bool get focused => shell.focusedAppId == skalAppId && !shell.shellTakesKeyboard && shell.topWindowOf(skalAppId) != null;

  bool _onMenu(String action) {
    final w = _top;
    if (w == null) {
      if (action == 'new_tab' || action == 'new_window' || action == 'settings') {
        open();
        if (action == 'settings') _top?.perform(action);
        return true;
      }
      return false;
    }
    return w.perform(action);
  }

  void act(SkalWindow w, String action) {
    if (!w.perform(action)) shell.performMenuAction(skalAppId, action);
  }

  bool _guard(List<int> ids) {
    final asked = [
      for (final id in ids)
        if (_windows[id] case final w?)
          if (!w.mayClose(() => shell.closeWindow(id))) w.id,
    ];
    if (asked.isEmpty) return false;
    // The question is on the window: show it.
    final w = shell.windowById(asked.last);
    if (w != null) w.minimized ? shell.restoreWindow(w.id) : shell.focusWindow(w.id);
    // The others can go already.
    for (final id in ids) {
      if (!asked.contains(id)) shell.closeWindow(id);
    }
    return true;
  }

  void _onShell() {
    final there = {for (final w in shell.windows) w.id};
    for (final id in _windows.keys.where((id) => !there.contains(id)).toList()) {
      final w = _windows.remove(id)!;
      final sessions = w.sessions.toList();
      w.dispose();
      for (final s in sessions) {
        s.hangUp();
      }
      // Its picture is still fading out.
      Timer(const Duration(seconds: 2), () {
        for (final s in sessions) {
          s.dispose();
        }
      });
    }
  }

  void _onSettings() {
    for (final w in _windows.values) {
      w.changed();
    }
    notifyListeners();
  }

  // ── the `skal` command ───────────────────────────────────────────────────

  /// Waits for `skal` started by others: apps that need a terminal.
  Future<void> listen([String? path]) async {
    final env = Platform.environment;
    final run = env['XDG_RUNTIME_DIR'] ?? '';
    if (path == null && !run.startsWith('/')) return;
    final p = path ?? '$run/klara-skal-${env['WAYLAND_DISPLAY'] ?? ''}.sock';
    final address = InternetAddress(p, type: InternetAddressType.unix);
    try {
      if (FileSystemEntity.typeSync(p) == FileSystemEntityType.unixDomainSock) {
        try {
          (await Socket.connect(address, 0)).destroy();
          debugPrint('[Skal] $p belongs to another Klara');
          return;
        } on SocketException {
          File(p).deleteSync(); // left over
        }
      }
      final server = _server = await ServerSocket.bind(address, 0);
      _socketPath = p;
      await Process.run('chmod', ['600', p]);
      server.listen((s) => open(session: SkalSession(link: SkalLink.socket(s), scrollback: settings.scrollback)));
    } on IOException catch (e) {
      debugPrint('[Skal] no socket: $e');
    }
  }

  @override
  void dispose() {
    shell
      ..removeListener(_onShell)
      ..unregisterMenuHandler(skalAppId)
      ..unregisterCloseGuard(skalAppId);
    unawaited(_server?.close());
    final p = _socketPath;
    if (p != null && FileSystemEntity.typeSync(p) == FileSystemEntityType.unixDomainSock) File(p).deleteSync();
    for (final w in _windows.values) {
      final all = w.sessions.toList();
      w.dispose();
      for (final s in all) {
        s.dispose();
      }
    }
    _windows.clear();
    settings.dispose();
    super.dispose();
  }
}

/// ⇧ with Page Up, Page Down, Home and End move through the scrollback.
bool handleScrollKey(KeyEvent e, SkalSession s) {
  if (!HardwareKeyboard.instance.isShiftPressed || !s.scroll.hasClients || s.terminal.isUsingAltBuffer) return false;
  final p = s.scroll.position;
  final double to;
  if (e.logicalKey == LogicalKeyboardKey.pageUp) {
    to = p.pixels - p.viewportDimension * 0.9;
  } else if (e.logicalKey == LogicalKeyboardKey.pageDown) {
    to = p.pixels + p.viewportDimension * 0.9;
  } else if (e.logicalKey == LogicalKeyboardKey.home) {
    to = 0;
  } else if (e.logicalKey == LogicalKeyboardKey.end) {
    to = p.maxScrollExtent;
  } else {
    return false;
  }
  s.scroll.jumpTo(to.clamp(0, p.maxScrollExtent));
  return true;
}
