import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';
import 'package:klara_core/klara_core.dart';

import 'client_pictures.dart';
import 'client_surface.dart';

/// Height of the server-side chrome above a client's content: the 52 px
/// title bar plus its 1 px divider (see Sora's `SimWindow`).
const double kClientTitleBarHeight = 53;

/// A keyboard layout offered by the compositor.
@immutable
class KeyboardLayout {
  const KeyboardLayout(this.name, this.short);

  /// e.g. `Bulgarian (traditional phonetic)`.
  final String name;

  /// Layout code, e.g. `bg`.
  final String short;
}

/// [ShellController] backed by the Klara compositor.
///
/// Shell-drawn apps (Finder) and apps without [AppEntry.exec] behave exactly
/// like in [SimulatedShell]. Wayland clients become [ShellWindow]s whose
/// content is a [ClientSurface] hole; the compositor is told where they are
/// ([ClientLayout]), which size to use (`configure`), their state and which
/// one has keyboard focus.
///
/// Protocol: see `klara/src/shell.hpp` (channel `klara/shell`, JSON method codec).
class WaylandShell extends SimulatedShell {
  WaylandShell({
    required super.catalog,
    required super.pinned,
    MethodChannel channel = const MethodChannel('klara/shell', JSONMethodCodec()),
  })  : _channel = channel,
        super(launchDelay: const Duration(milliseconds: 1500)) {
    layout = ClientLayout(
      onLayout: _sendLayout,
      order: _stackRank,
      onWatch: (ids) => _invoke('watch', {'ids': ids}),
    );
    _channel.setMethodCallHandler(_onCall);
    _hello();
  }

  final MethodChannel _channel;

  /// Reports client rects to the compositor after each frame.
  late final ClientLayout layout;

  /// Pictures of clients, for whenever they cannot be shown directly.
  final ClientPictures pictures = ClientPictures();

  final Map<int, int> _clientToWindow = {};
  final Map<int, int> _windowToClient = {};

  /// Content size last asked for with `configure`, and when.
  final Map<int, Size> _requested = {};
  final Map<int, DateTime> _requestedAt = {};
  final Map<int, (bool, bool)> _sentState = {};

  /// Apps started by [launch], by process id.
  final Map<int, String> _pidApp = {};
  final Map<String, Timer> _launchTimeouts = {};
  int? _sentFocus = -1;

  /// Clients that just went away: their windows are still animating out.
  final Map<int, int> _closing = {};
  final Set<Timer> _timers = {};

  /// The compositor's client id behind a shell window, if it is a client.
  int? clientIdOf(int windowId) => _windowToClient[windowId] ?? _closing[windowId];

  // ── keyboard layouts, attention, lock ────────────────────────────────────

  List<KeyboardLayout> _layouts = const [];
  int _activeLayout = 0;
  final Set<String> _attention = {};
  bool _locked = false;
  double _scale = 1;

  /// Installed keyboard layouts; Super+Space switches between them.
  List<KeyboardLayout> get keyboardLayouts => _layouts;
  int get activeKeyboardLayout => _activeLayout;
  void setKeyboardLayout(int index) => _invoke('setLayout', {'index': index});

  @override
  Set<String> get attentionApps => Set.unmodifiable(_attention);

  /// The session is covered by a locker.
  bool get locked => _locked;

  double get scale => _scale;
  void setScale(double scale) {
    _scale = scale;
    _invoke('setScale', {'scale': scale});
    notifyListeners();
  }

  /// Close all windows, then end the session. False when a window stayed
  /// open (e.g. it asks to save changes).
  Future<bool> logout() async => await _channel.invokeMethod<bool>('logout') ?? false;

  void _after(Duration d, void Function() f) {
    late final Timer t;
    t = Timer(d, () {
      _timers.remove(t);
      f();
    });
    _timers.add(t);
  }

  void _requestAttention(String appId) {
    if (appId == focusedAppId || !_attention.add(appId)) return;
    notifyListeners();
    // A few hops, not an endless dance.
    _after(const Duration(seconds: 3), () {
      if (_attention.remove(appId)) notifyListeners();
    });
  }

  // ── work area ────────────────────────────────────────────────────────────

  Rect _baseArea = Rect.zero;
  EdgeInsets _reserved = EdgeInsets.zero;
  (Rect, bool)? _sentArea;

  /// [workArea] is what Pane and Dock leave; panels of other programs
  /// (layer-shell) may take a further part of it.
  @override
  void setScreen(Size screen, Rect workArea) {
    _baseArea = workArea;
    super.setScreen(screen, _reserved.deflateRect(workArea));
    _syncWorkArea();
  }

  void _syncWorkArea() {
    final now = (_baseArea, fullscreenWindow != null);
    if (_baseArea.isEmpty || now == _sentArea) return;
    _sentArea = now;
    _invoke('workArea', {
      'x': _baseArea.left.round(),
      'y': _baseArea.top.round(),
      'w': _baseArea.width.round(),
      'h': _baseArea.height.round(),
      'fullscreen': now.$2,
    });
  }

  bool isClientWindow(int windowId) => _windowToClient.containsKey(windowId);

  // ── compositor → shell ───────────────────────────────────────────────────

  Future<void> _hello() async {
    try {
      final screen = await _channel.invokeMethod<Object?>('hello');
      if (screen is Map) _scale = (screen['scale'] as num?)?.toDouble() ?? 1;
      layout.invalidate();
    } on MissingPluginException {
      debugPrint('[WaylandShell] not running under Klara');
    }
  }

  Future<Object?> _onCall(MethodCall call) async {
    final a = (call.arguments as Map?)?.cast<String, Object?>() ?? const {};
    final id = (a['id'] as num?)?.toInt() ?? 0;
    switch (call.method) {
      case 'map':
        _map(id, a);
      case 'unmap':
        _unmap(id);
      case 'title':
        final w = _windowToClientInverse(id);
        if (w != null) setWindowTitle(w, (a['title'] as String?) ?? '');
      case 'geometry':
        _geometry(id, (a['width'] as num).toDouble(), (a['height'] as num).toDouble());
      case 'activate':
        final w = _windowToClientInverse(id);
        if (w != null) focusWindow(w);
      case 'attention':
        final app = windowById(_windowToClientInverse(id) ?? -1)?.appId;
        if (app != null) _requestAttention(app);
      case 'keyboard':
        _layouts = [
          for (final l in (a['layouts'] as List? ?? const []).cast<Map>())
            KeyboardLayout(l['name'] as String? ?? '', l['short'] as String? ?? ''),
        ];
        _activeLayout = (a['active'] as num?)?.toInt() ?? 0;
        notifyListeners();
      case 'reserved':
        double side(String k) => (a[k] as num?)?.toDouble() ?? 0;
        _reserved = EdgeInsets.fromLTRB(side('left'), side('top'), side('right'), side('bottom'));
        if (!_baseArea.isEmpty) setScreen(screenSize, _baseArea);
      case 'locked':
        _locked = a['locked'] == true;
        notifyListeners();
      case 'requestMaximize':
        final w = _windowToClientInverse(id);
        if (w != null) toggleZoom(w);
      case 'requestFullscreen':
        final w = _windowToClientInverse(id);
        if (w != null) toggleFullscreen(w);
      case 'requestMinimize':
        final w = _windowToClientInverse(id);
        if (w != null) minimizeWindow(w);
      default:
        debugPrint('[WaylandShell] unknown call ${call.method}');
    }
    return null;
  }

  int? _windowToClientInverse(int clientId) => _clientToWindow[clientId];

  void _map(int clientId, Map<String, Object?> a) {
    if (_clientToWindow.containsKey(clientId)) return;
    final xdgAppId = (a['appId'] as String?) ?? '';
    final title = (a['title'] as String?) ?? '';
    final pid = (a['pid'] as num?)?.toInt() ?? 0;

    // Which app is this? The one we started, else a catalog entry with the
    // same id, else a new app made up from the client's own metadata.
    var appId = _pidApp[pid] ?? (appById(xdgAppId) != null ? xdgAppId : null);
    if (appId == null) {
      appId = xdgAppId.isEmpty ? 'client.$clientId' : xdgAppId;
      registerApp(AppEntry(
        id: appId,
        name: title.isNotEmpty ? title : (xdgAppId.isNotEmpty ? xdgAppId.split('.').last : 'App'),
        iconName: xdgAppId.isNotEmpty ? xdgAppId : 'application-x-executable',
      ));
    }
    _launchTimeouts.remove(appId)?.cancel();

    var w = (a['width'] as num?)?.toDouble() ?? 0;
    var h = (a['height'] as num?)?.toDouble() ?? 0;
    // What the client has now; a different size gets a configure.
    final committed = Size(w, h);
    if (w <= 0 || h <= 0) {
      w = 760;
      h = 470;
    }
    final area = workArea;
    final size = Size(w, h + kClientTitleBarHeight);
    final cascade = (_clientToWindow.length % 8) * 30.0;
    final rect = Rect.fromLTWH(
      (area.center.dx - size.width / 2 + cascade).clamp(area.left, area.right - 100),
      (area.top + (area.height - size.height) / 3 + cascade).clamp(area.top, area.bottom - 60),
      size.width,
      size.height,
    );
    // Register the mapping first: openWindow notifies listeners.
    final windowId = nextWindowId;
    _clientToWindow[clientId] = windowId;
    _windowToClient[windowId] = clientId;
    _requested[clientId] = committed;
    final got = openWindow(appId, title: title.isNotEmpty ? title : null, rect: rect);
    assert(got == windowId, 'window id prediction out of sync');
  }

  void _unmap(int clientId) {
    final windowId = _clientToWindow.remove(clientId);
    _requested.remove(clientId);
    _requestedAt.remove(clientId);
    _sentState.remove(clientId);
    if (windowId == null) return;
    _windowToClient.remove(windowId);
    _closing[windowId] = clientId;
    _after(const Duration(seconds: 1), () {
      _closing.remove(windowId);
      pictures.forget(clientId);
    });
    final appId = windowById(windowId)?.appId;
    super.closeWindow(windowId);
    // A client app without windows and without a process we track is gone.
    if (appId != null &&
        !windows.any((w) => w.appId == appId) &&
        !_pidApp.containsValue(appId) &&
        !(appById(appId)?.persistent ?? false)) {
      setRunState(appId, null);
    }
  }

  void _geometry(int clientId, double cw, double ch) {
    final windowId = _clientToWindow[clientId];
    final w = windowId == null ? null : windowById(windowId);
    if (w == null) return;
    // While a resize is in flight the client still commits older sizes;
    // only adopt sizes the client chose on its own (min/max, fixed size).
    final at = _requestedAt[clientId];
    if (at != null && DateTime.now().difference(at) < const Duration(milliseconds: 400)) return;
    final want = Size(cw, ch + kClientTitleBarHeight);
    if ((w.rect.size.width - want.width).abs() < 1 && (w.rect.size.height - want.height).abs() < 1) return;
    _requested[clientId] = Size(cw, ch);
    updateWindow(w.copyWith(rect: w.rect.topLeft & want));
  }

  // ── shell → compositor ───────────────────────────────────────────────────

  int _stackRank(int clientId) {
    final windowId = _clientToWindow[clientId];
    final all = windows;
    for (var i = 0; i < all.length; i++) {
      if (all[i].id == windowId) return i;
    }
    return -1;
  }

  void _sendLayout(List<Map<String, int>> list) => _invoke('layout', {'windows': list});

  void _invoke(String method, Object? args) {
    _channel.invokeMethod<Object?>(method, args).catchError((Object e) {
      debugPrint('[WaylandShell] $method failed: $e');
      return null;
    });
  }

  @override
  void notifyListeners() {
    super.notifyListeners();
    _syncCompositor();
  }

  /// Push sizes, states and keyboard focus that follow from the model.
  void _syncCompositor() {
    _attention.remove(focusedAppId);
    _syncWorkArea();
    for (final w in windows) {
      final c = _windowToClient[w.id];
      if (c == null) continue;
      final content = Size(w.rect.width, w.rect.height - kClientTitleBarHeight);
      final last = _requested[c];
      if (content.width >= 1 && content.height >= 1 &&
          (last == null || (last.width - content.width).abs() >= 1 || (last.height - content.height).abs() >= 1)) {
        _requested[c] = content;
        _requestedAt[c] = DateTime.now();
        _invoke('configure', {'id': c, 'width': content.width.round(), 'height': content.height.round()});
      }
      final state = (w.zoomed, w.fullscreen);
      if (_sentState[c] != state) {
        _sentState[c] = state;
        _invoke('state', {'id': c, 'maximized': w.zoomed, 'fullscreen': w.fullscreen});
      }
    }
    int? focus;
    if (!exposeActive) {
      final top = topWindowOf(focusedAppId);
      if (top != null) focus = _windowToClient[top.id];
    }
    if (focus != _sentFocus) {
      _sentFocus = focus;
      _invoke('focus', {'id': focus});
    }
  }

  // ── overrides for client windows ────────────────────────────────────────

  @override
  void launch(String appId) {
    final app = appById(appId);
    final exec = app?.exec;
    if (exec == null || exec.isEmpty || runningApps.containsKey(appId)) {
      super.launch(appId);
      return;
    }
    setRunState(appId, AppRunState.launching);
    _spawn(appId, exec);
  }

  Future<void> _spawn(String appId, List<String> exec) async {
    try {
      // Lets the app prove to xdg-activation that the user started it.
      final token = await _channel.invokeMethod<Object?>('activationToken').catchError((Object _) => null);
      final p = await Process.start(
        exec.first,
        exec.sublist(1),
        mode: ProcessStartMode.inheritStdio,
        environment: {
          if (token is String && token.isNotEmpty) ...{'XDG_ACTIVATION_TOKEN': token, 'DESKTOP_STARTUP_ID': token},
        },
      );
      _pidApp[p.pid] = appId;
      // Give up the bounce if no window shows up.
      _launchTimeouts[appId]?.cancel();
      _launchTimeouts[appId] = Timer(const Duration(seconds: 20), () {
        _launchTimeouts.remove(appId);
        if (runningApps[appId] == AppRunState.launching) setRunState(appId, null);
      });
      unawaited(p.exitCode.then((code) {
        _pidApp.remove(p.pid);
        debugPrint('[WaylandShell] $appId exited ($code)');
        if (!_pidApp.containsValue(appId) && !windows.any((w) => w.appId == appId)) {
          _launchTimeouts.remove(appId)?.cancel();
          setRunState(appId, null);
        }
      }));
    } on ProcessException catch (e) {
      debugPrint('[WaylandShell] cannot start $appId: $e');
      setRunState(appId, null);
    }
  }

  @override
  void activate(String appId) {
    // A client app with no window left (e.g. all closed) cannot be given a
    // simulated one: start a new instance instead.
    final exec = appById(appId)?.exec;
    if (exec != null && runningApps[appId] == AppRunState.running && !windows.any((w) => w.appId == appId)) {
      _spawn(appId, exec);
      return;
    }
    super.activate(appId);
  }

  @override
  void closeWindow(int windowId) {
    final c = _windowToClient[windowId];
    if (c == null) {
      super.closeWindow(windowId);
      return;
    }
    // The window goes away when the client unmaps it (it may ask first).
    _invoke('close', {'id': c});
  }

  @override
  void quit(String appId) {
    final clients = [
      for (final w in windows)
        if (w.appId == appId && _windowToClient.containsKey(w.id)) _windowToClient[w.id]!,
    ];
    if (clients.isEmpty) {
      super.quit(appId);
      return;
    }
    for (final c in clients) {
      _invoke('close', {'id': c});
    }
  }

  @override
  void performMenuAction(String appId, String actionId) {
    final exec = appById(appId)?.exec;
    if (actionId == 'new_window' && exec != null && !dispatchToInProcessApp(appId, actionId)) {
      _spawn(appId, exec);
      return;
    }
    super.performMenuAction(appId, actionId);
  }

  /// Stop the compositor (ends the session).
  void shutdown() => _invoke('quit', null);

  @override
  void dispose() {
    layout.dispose();
    pictures.dispose();
    for (final t in _timers) {
      t.cancel();
    }
    for (final t in _launchTimeouts.values) {
      t.cancel();
    }
    _channel.setMethodCallHandler(null);
    super.dispose();
  }
}
