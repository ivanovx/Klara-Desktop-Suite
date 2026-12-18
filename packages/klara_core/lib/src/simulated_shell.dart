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
  })  : _catalog = List.unmodifiable(catalog),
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
  String? _exposed;
  int _nextWindowId = 1;

  @override
  List<AppEntry> get catalog => _catalog;
  @override
  List<String> get pinnedAppIds => List.unmodifiable(_pinned);
  @override
  Map<String, AppRunState> get runningApps => Map.unmodifiable(_running);
  @override
  List<ShellWindow> get windows => List.unmodifiable(_windows);
  @override
  String get focusedAppId => _focused;
  @override
  String? get exposedAppId => _exposed;

  @override
  void launch(String appId) {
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
    final visible = _windows.where((w) => w.appId == appId && !w.minimized).toList();
    if (visible.isEmpty) {
      final minimized = _windows.where((w) => w.appId == appId).toList();
      if (minimized.isNotEmpty) {
        _replace(minimized.last.copyWith(minimized: false));
        visible.add(_windows.firstWhere((w) => w.id == minimized.last.id));
      } else {
        _openWindow(appId);
      }
    }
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
    _windows
      ..remove(w)
      ..add(w);
    _focused = w.appId;
    notifyListeners();
  }

  @override
  void minimizeWindow(int windowId) {
    final w = _byId(windowId);
    if (w == null || w.minimized) return;
    _replace(w.copyWith(minimized: true));
    notifyListeners();
  }

  @override
  void restoreWindow(int windowId) {
    final w = _byId(windowId);
    if (w == null) return;
    _windows.remove(w);
    _windows.add(w.copyWith(minimized: false));
    _focused = w.appId;
    notifyListeners();
  }

  @override
  void closeWindow(int windowId) {
    _windows.removeWhere((w) => w.id == windowId);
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
    final top = _topWindowOf(appId);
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
  void requestExpose(String appId) {
    _exposed = appId;
    notifyListeners();
  }

  @override
  void dismissExpose() {
    if (_exposed == null) return;
    _exposed = null;
    notifyListeners();
  }

  @override
  void dispose() {
    for (final t in _launchTimers.values) {
      t.cancel();
    }
    super.dispose();
  }

  // ── helpers ──────────────────────────────────────────────────────────────

  void _openWindow(String appId) {
    final n = _nextWindowId++;
    final cascade = (n % 8) * 30.0;
    _windows.add(ShellWindow(
      id: n,
      appId: appId,
      title: appById(appId)?.name ?? appId,
      rect: Rect.fromLTWH(180 + cascade, 90 + cascade, 760, 470),
    ));
  }

  ShellWindow? _byId(int id) {
    for (final w in _windows) {
      if (w.id == id) return w;
    }
    return null;
  }

  ShellWindow? _topWindowOf(String appId) {
    for (final w in _windows.reversed) {
      if (w.appId == appId && !w.minimized) return w;
    }
    return null;
  }

  void _raise(int windowId) {
    final w = _byId(windowId);
    if (w == null) return;
    _windows
      ..remove(w)
      ..add(w);
    _focused = w.appId;
  }

  void _replace(ShellWindow w) {
    final i = _windows.indexWhere((x) => x.id == w.id);
    if (i >= 0) _windows[i] = w;
  }

  void _focusTopmost() {
    for (final w in _windows.reversed) {
      if (!w.minimized) {
        _focused = w.appId;
        return;
      }
    }
    _focused = finderAppId;
  }
}
