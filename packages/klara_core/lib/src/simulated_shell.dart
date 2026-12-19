import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import 'app_entry.dart';
import 'shell_controller.dart';

/// In-process stand-in for the compositor: fakes launch latency and windows
/// so Dock and Pane behaviour can be developed on any desktop OS.
class SimulatedShell extends ShellController {
  SimulatedShell({
    required List<AppEntry> catalog,
    required List<String> pinned,
    this.launchDelay = const Duration(milliseconds: 1500),
  })  : _catalog = [...catalog],
        _pinned = [...pinned] {
    _running[finderAppId] = AppRunState.running;
    _openWindow(finderAppId);
  }

  final Duration launchDelay;
  final List<AppEntry> _catalog;
  final List<String> _pinned;
  final Map<String, AppRunState> _running = {};
  final List<ShellWindow> _windows = [];
  final Map<String, Timer> _launchTimers = {};
  String _focused = finderAppId;

  /// The window chosen last, while a dialog of it may lie above.
  int? _chosen;
  String? _exposed;
  bool _exposeActive = false;
  int _nextWindowId = 1;
  int _spaceCount = 2;
  int _space = 0;

  @override
  List<AppEntry> get catalog => List.unmodifiable(_catalog);
  @override
  List<String> get pinnedAppIds => List.unmodifiable(_pinned);
  @override
  Map<String, AppRunState> get runningApps => Map.unmodifiable(_running);
  @override
  List<ShellWindow> get windows => List.unmodifiable(_windows);
  @override
  String get focusedAppId => _focused;
  @override
  ShellWindow? get focusedWindow {
    final w = _chosen == null ? null : _byId(_chosen!);
    if (w != null && w.appId == _focused && !w.minimized && w.space == _space) return w;
    return _topWindowOf(_focused);
  }

  @override
  String? get exposedAppId => _exposed;
  @override
  bool get exposeActive => _exposeActive;
  @override
  int get spaceCount => _spaceCount;
  @override
  int get currentSpace => _space;

  // ── Spaces ───────────────────────────────────────────────────────────────

  @override
  void switchSpace(int index) {
    final i = index.clamp(0, _spaceCount - 1);
    final changed = i != _space;
    _space = i;
    _exposeActive = false;
    _exposed = null;
    if (changed) _focusTopmost();
    notifyListeners();
  }

  @override
  void addSpace() {
    if (_spaceCount >= 16) return;
    _spaceCount++;
    notifyListeners();
  }

  @override
  void removeSpace(int index) {
    if (_spaceCount <= 1 || index < 0 || index >= _spaceCount) return;
    final target = index == 0 ? 0 : index - 1;
    for (var k = 0; k < _windows.length; k++) {
      final w = _windows[k];
      if (w.space == index) {
        _windows[k] = w.copyWith(space: target);
      } else if (w.space > index) {
        _windows[k] = w.copyWith(space: w.space - 1);
      }
    }
    _spaceCount--;
    if (_space > index || _space >= _spaceCount) _space = (_space - 1).clamp(0, _spaceCount - 1);
    _focusTopmost();
    notifyListeners();
  }

  @override
  void moveWindowToSpace(int windowId, int space) {
    final w = _byId(windowId);
    if (w == null || space < 0 || space >= _spaceCount || w.space == space) return;
    _replace(w.copyWith(space: space));
    if (w.appId == _focused) _focusTopmost();
    notifyListeners();
  }

  @override
  int openWindow(String appId, {String? title, Rect? rect}) {
    if (!_running.containsKey(appId)) _running[appId] = AppRunState.running;
    final id = _openWindow(appId, title: title, rect: rect);
    _focused = appId;
    notifyListeners();
    return id;
  }

  @override
  void setWindowTitle(int windowId, String title) {
    final w = _byId(windowId);
    if (w == null || w.title == title) return;
    _replace(w.copyWith(title: title));
    notifyListeners();
  }

  @override
  void focusDesktop() {
    if (_focused == finderAppId) return;
    _focused = finderAppId;
    notifyListeners();
  }

  @override
  void launch(String appId) {
    if (appId == launcherAppId) return setLaunchpad(true);
    if (_running.containsKey(appId)) {
      activate(appId);
      return;
    }
    if (appById(appId) == null) return;
    _running[appId] = AppRunState.launching;
    notifyListeners();
    _launchTimers[appId] = Timer(launchDelay, () {
      _launchTimers.remove(appId);
      if (!_running.containsKey(appId)) return;
      _running[appId] = AppRunState.running;
      _openWindow(appId);
      _focused = appId;
      notifyListeners();
    });
  }

  @override
  void activate(String appId) {
    if (!_running.containsKey(appId)) {
      launch(appId);
      return;
    }
    if (_running[appId] == AppRunState.launching) return;
    bool here(ShellWindow w) => w.appId == appId && w.space == _space;
    if (!_windows.any((w) => here(w) && !w.minimized)) {
      final elsewhere = _windows.where((w) => w.appId == appId && !w.minimized).toList();
      final minimized = _windows.where((w) => w.appId == appId && w.minimized).toList();
      if (elsewhere.isNotEmpty) {
        // Like macOS: activating an app jumps to the Space of its window.
        _space = elsewhere.last.space;
      } else if (minimized.isNotEmpty) {
        _replace(minimized.last.copyWith(minimized: false, space: _space));
      } else {
        _openWindow(appId);
      }
    }
    _exposeActive = false;
    _exposed = null;
    _chosen = null;
    // Raise all of the app's windows, keeping their relative order.
    final raised = _windows.where((w) => w.appId == appId).toList();
    _windows
      ..removeWhere((w) => w.appId == appId)
      ..addAll(raised);
    _focused = appId;
    notifyListeners();
  }

  @override
  void quit(String appId) {
    final app = appById(appId);
    if (app == null) return;
    if (closeHeldBack(appId, [for (final w in _windows) if (w.appId == appId) w.id])) return;
    _windows.removeWhere((w) => w.appId == appId);
    if (!app.persistent) {
      _launchTimers.remove(appId)?.cancel();
      _running.remove(appId);
    }
    if (_focused == appId && !app.persistent) _focusTopmost();
    notifyListeners();
  }

  @override
  void focusWindow(int windowId) {
    final w = _byId(windowId);
    if (w == null) return;
    _putOnTop(w);
    _focused = w.appId;
    _space = w.space;
    _exposeActive = false;
    _exposed = null;
    notifyListeners();
  }

  @override
  void minimizeWindow(int windowId) {
    final w = _byId(windowId);
    if (w == null || w.minimized) return;
    // Like macOS the app stays active after minimizing its window.
    _replace(w.copyWith(minimized: true));
    // Its dialogs wait in the Dock too, and come back with it.
    for (final d in _windows.where((d) => parentOf(d.id) == windowId && !d.minimized).toList()) {
      minimizeWindow(d.id);
    }
    notifyListeners();
  }

  @override
  void restoreWindow(int windowId) {
    final w = _byId(windowId);
    if (w == null) return;
    _windows.remove(w);
    // A minimized window comes back on the Space you are looking at.
    _windows.add(w.copyWith(minimized: false, space: w.minimized ? _space : w.space));
    for (final d in _windows.where((d) => parentOf(d.id) == windowId && d.minimized).toList()) {
      restoreWindow(d.id);
    }
    if (!w.minimized) _space = w.space;
    _focused = w.appId;
    _chosen = w.id;
    _exposeActive = false;
    _exposed = null;
    notifyListeners();
  }

  @override
  void closeWindow(int windowId) {
    final w = _byId(windowId);
    if (w != null && closeHeldBack(w.appId, [windowId])) return;
    _windows.removeWhere((w) => w.id == windowId);
    if (w != null && w.appId == _focused && _topWindowOf(w.appId) == null) _focusTopmost();
    notifyListeners();
  }

  @override
  void moveWindow(int windowId, Offset delta) {
    final w = _byId(windowId);
    if (w == null || w.fullscreen) return;
    var r = w.rect.shift(delta);
    // The title bar may not slide under the Pane.
    if (r.top < _workArea.top) r = r.shift(Offset(0, _workArea.top - r.top));
    // Dragging a zoomed window "unzooms" it but keeps its size.
    _replace(w.copyWith(rect: r, zoomed: false, clearRestoreRect: w.zoomed));
    notifyListeners();
  }

  @override
  void resizeWindow(int windowId, Rect rect) {
    final w = _byId(windowId);
    if (w == null || w.fullscreen) return;
    // A real client would answer the configure with a commit; here we
    // "commit" immediately.
    _replace(w.copyWith(rect: rect, zoomed: false, clearRestoreRect: w.zoomed));
    notifyListeners();
  }

  @override
  void toggleZoom(int windowId) {
    final w = _byId(windowId);
    if (w == null || w.fullscreen) return;
    if (w.zoomed) {
      _replace(w.copyWith(rect: w.restoreRect ?? w.rect, zoomed: false, clearRestoreRect: true));
    } else {
      _replace(w.copyWith(rect: _workArea, zoomed: true, restoreRect: w.rect));
    }
    _raise(windowId);
    notifyListeners();
  }

  @override
  void toggleFullscreen(int windowId) {
    final w = _byId(windowId);
    if (w == null) return;
    if (w.fullscreen) {
      _replace(w.copyWith(rect: w.restoreRect ?? w.rect, fullscreen: false, clearRestoreRect: true));
    } else {
      // A zoomed window leaves fullscreen back to its un-zoomed rect.
      final back = w.zoomed ? (w.restoreRect ?? w.rect) : w.rect;
      _replace(w.copyWith(
        rect: Offset.zero & _screen,
        fullscreen: true,
        zoomed: false,
        restoreRect: back,
      ));
    }
    _raise(windowId);
    notifyListeners();
  }

  Size _screen = const Size(1440, 900);
  Rect _workArea = const Rect.fromLTWH(0, 30, 1440, 780);

  @override
  Size get screenSize => _screen;
  @override
  Rect get workArea => _workArea;

  @override
  void setScreen(Size screen, Rect workArea) {
    if (screen == _screen && workArea == _workArea) return;
    _screen = screen;
    _workArea = workArea;
    // Keep zoomed / fullscreen windows fitted to the new screen.
    for (final w in _windows.toList()) {
      if (w.fullscreen) _replace(w.copyWith(rect: Offset.zero & screen));
      if (w.zoomed) _replace(w.copyWith(rect: workArea));
    }
    notifyListeners();
  }

  @override
  void setPinned(String appId, bool pinned) {
    if (pinned && !_pinned.contains(appId)) {
      _pinned.add(appId);
    } else if (!pinned) {
      _pinned.remove(appId);
    }
    notifyListeners();
  }

  @override
  void movePinned(String appId, int toIndex) {
    final from = _pinned.indexOf(appId);
    if (from < 0) return;
    final to = toIndex.clamp(0, _pinned.length - 1);
    if (from == to) return;
    _pinned
      ..removeAt(from)
      ..insert(to, appId);
    notifyListeners();
  }

  @override
  void performMenuAction(String appId, String actionId) {
    if (dispatchToInProcessApp(appId, actionId)) return;
    final top = appId == _focused ? focusedWindow : _topWindowOf(appId);
    switch (actionId) {
      case 'quit':
        quit(appId);
      case 'new_window':
        _openWindow(appId);
        _focused = appId;
        notifyListeners();
      case 'close_window':
        if (top != null) closeWindow(top.id);
      case 'minimize':
        if (top != null) minimizeWindow(top.id);
      case 'zoom':
        if (top != null) toggleZoom(top.id);
      case 'enter_fullscreen':
        if (top != null) toggleFullscreen(top.id);
      case 'hide':
        for (final w in _windows.where((w) => w.appId == appId).toList()) {
          _replace(w.copyWith(minimized: true));
        }
        _focusTopmost();
        notifyListeners();
      case 'bring_all_to_front':
        activate(appId);
      case 'system_settings':
        launch('settings');
      case 'pod_store':
        launch('store');
      default:
        debugPrint('[SimulatedShell] menu action "$actionId" for $appId (not simulated)');
    }
  }

  @override
  void requestExpose(String? appId) {
    _exposed = appId;
    _exposeActive = true;
    notifyListeners();
  }

  @override
  void dismissExpose() {
    if (!_exposeActive) return;
    _exposed = null;
    _exposeActive = false;
    notifyListeners();
  }

  @override
  void dispose() {
    for (final t in _launchTimers.values) {
      t.cancel();
    }
    super.dispose();
  }

  // ── hooks for real backends (WaylandShell) ──────────────────────────────

  /// Id the next window will get (lets a backend map ids before listeners run).
  @protected
  int get nextWindowId => _nextWindowId;

  /// Add an app discovered at runtime (a client with an unknown app id).
  @protected
  void registerApp(AppEntry app) {
    if (appById(app.id) == null) _catalog.add(app);
  }

  /// Add an app or replace its entry (installed, updated).
  @protected
  void putApp(AppEntry app) {
    final i = _catalog.indexWhere((a) => a.id == app.id);
    i < 0 ? _catalog.add(app) : _catalog[i] = app;
    notifyListeners();
  }

  /// Forget an app (uninstalled), also in the Dock.
  @protected
  void removeApp(String appId) {
    _catalog.removeWhere((a) => a.id == appId);
    _pinned.remove(appId);
    notifyListeners();
  }

  /// Set (or clear, with null) an app's run state without opening windows.
  @protected
  void setRunState(String appId, AppRunState? state) {
    if (state == null) {
      if (appById(appId)?.persistent ?? false) return;
      _launchTimers.remove(appId)?.cancel();
      _running.remove(appId);
      if (_focused == appId) _focusTopmost();
    } else {
      _running[appId] = state;
    }
    notifyListeners();
  }

  /// Replace a window's state (e.g. the size a client committed).
  @protected
  void updateWindow(ShellWindow w) {
    _replace(w);
    notifyListeners();
  }

  // ── helpers ──────────────────────────────────────────────────────────────

  int _openWindow(String appId, {String? title, Rect? rect}) {
    final n = _nextWindowId++;
    _chosen = null;
    final cascade = (n % 8) * 30.0;
    _windows.add(ShellWindow(
      id: n,
      appId: appId,
      title: title ?? appById(appId)?.name ?? appId,
      rect: rect ?? Offset(180 + cascade, 90 + cascade) & (appById(appId)?.windowSize ?? const Size(760, 470)),
      space: _space,
    ));
    return n;
  }

  ShellWindow? _byId(int id) {
    for (final w in _windows) {
      if (w.id == id) return w;
    }
    return null;
  }

  ShellWindow? _topWindowOf(String appId) {
    for (final w in _windows.reversed) {
      if (w.appId == appId && !w.minimized && w.space == _space) return w;
    }
    return null;
  }

  void _raise(int windowId) {
    final w = _byId(windowId);
    if (w == null) return;
    _putOnTop(w);
    _focused = w.appId;
  }

  void _putOnTop(ShellWindow w) {
    _chosen = w.id;
    final seen = {w.id};
    void up(ShellWindow w) {
      _windows
        ..remove(w)
        ..add(w);
      // Its dialogs come along and stay above it.
      for (final d in _windows.where((d) => parentOf(d.id) == w.id).toList()) {
        if (seen.add(d.id)) up(d);
      }
    }

    up(w);
  }

  void _replace(ShellWindow w) {
    final i = _windows.indexWhere((x) => x.id == w.id);
    if (i >= 0) _windows[i] = w;
  }

  void _focusTopmost() {
    for (final w in _windows.reversed) {
      if (!w.minimized && w.space == _space) {
        _focused = w.appId;
        return;
      }
    }
    _focused = finderAppId;
  }
}
