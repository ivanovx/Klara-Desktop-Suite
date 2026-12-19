import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:klara_core/klara_core.dart';
import 'package:klara_pod/klara_pod.dart';

import 'client_surface.dart';

/// Height of the server-side chrome above a client's content: the 52 px
/// title bar plus its 1 px divider (see Sora's `SimWindow`).
const double kClientTitleBarHeight = 53;

/// [ShellController] backed by the Klara compositor.
///
/// Shell-drawn apps (Finder) and apps without [AppEntry.exec] behave exactly
/// like in [SimulatedShell]. Wayland clients become [ShellWindow]s whose
/// content is a [ClientSurface] hole; the compositor is told where they are
/// ([ClientLayout]), which size to use (`configure`), their state and which
/// one has keyboard focus.
///
/// Protocol: see `klara/src/shell.c` (channel `klara/shell`, JSON method codec).
class WaylandShell extends SimulatedShell {
  WaylandShell({
    required super.catalog,
    required super.pinned,
    this.pods,
    this.quitGrace = const Duration(seconds: 3),
    MethodChannel channel = const MethodChannel('klara/shell', JSONMethodCodec()),
  })  : _channel = channel,
        // Apps the shell draws itself are there at once.
        super(launchDelay: const Duration(milliseconds: 200)) {
    layout = ClientLayout(onLayout: _sendLayout, order: _stackRank);
    _channel.setMethodCallHandler(_onCall);
    _hello();
    pods?.addListener(_syncPods);
    _podEvents = pods?.events.listen(_onPod);
    _syncPods();
  }

  final MethodChannel _channel;

  /// Installed AppImages; they join the catalog as `pod.<package id>`.
  final PodService? pods;
  StreamSubscription<PodEvent>? _podEvents;

  /// What each pod app's entry was made from, by app id.
  final Map<String, PodApp> _podApps = {};

  /// Pod apps asked to quit: ended once their windows are closed and they
  /// had [quitGrace] to leave by themselves.
  final Map<String, Timer?> _quitting = {};
  final Duration quitGrace;


  /// Reports client rects to the compositor after each frame.
  late final ClientLayout layout;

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

  /// The compositor's client id behind a shell window, if it is a client.
  int? clientIdOf(int windowId) => _windowToClient[windowId];

  bool isClientWindow(int windowId) => _windowToClient.containsKey(windowId);

  // ── compositor → shell ───────────────────────────────────────────────────

  Future<void> _hello() async {
    try {
      await _channel.invokeMethod<Object?>('hello');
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
      case 'idle':
        onIdle?.call();
      case 'title':
        final w = _windowToClientInverse(id);
        if (w != null) setWindowTitle(w, (a['title'] as String?) ?? '');
      case 'geometry':
        _geometry(id, (a['width'] as num).toDouble(), (a['height'] as num).toDouble());
      case 'activate':
        final w = _windowToClientInverse(id);
        if (w != null) focusWindow(w);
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

    // Which app is this? The AppImage whose cgroup the client runs in (an
    // app cannot fake that), else the program we started, else a catalog entry with the
    // same id, else a new app made up from the client's own metadata.
    final pod = podOfCgroup((a['cgroup'] as String?) ?? '');
    final podApp = pod == null ? null : _podApps[podAppId(pod.packageId)];
    var appId = (podApp != null ? podAppId(podApp.packageId) : null) ??
        _pidApp[pid] ??
        (appById(xdgAppId) != null ? xdgAppId : null);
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
    // Its first window ends the bounce.
    if (runningApps[appId] == AppRunState.launching) setRunState(appId, AppRunState.running);
    final got = openWindow(appId, title: title.isNotEmpty ? title : null, rect: rect);
    assert(got == windowId, 'window id prediction out of sync');
    if (pod != null) pods?.windowOpened(windowId, packageId: pod.packageId, instanceId: pod.instanceId);
  }

  void _unmap(int clientId) {
    final windowId = _clientToWindow.remove(clientId);
    _requested.remove(clientId);
    _requestedAt.remove(clientId);
    _sentState.remove(clientId);
    if (windowId == null) return;
    _windowToClient.remove(windowId);
    final appId = windowById(windowId)?.appId;
    super.closeWindow(windowId);
    if (appId != null && _podApps.containsKey(appId)) {
      pods?.windowClosed(windowId);
      _finishQuit(appId);
    }
    // A client app without windows and without a process we track is gone.
    if (appId != null &&
        !windows.any((w) => w.appId == appId) &&
        !_pidApp.containsValue(appId) &&
        !(_podApps[appId]?.isRunning ?? false) &&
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
    if (!shellTakesKeyboard) {
      final top = topWindowOf(focusedAppId);
      if (top != null) focus = _windowToClient[top.id];
    }
    if (focus != _sentFocus) {
      _sentFocus = focus;
      _invoke('focus', {'id': focus});
    }
  }

  // ── AppImages (Pod) ──────────────────────────────────────────────────────

  void _syncPods() {
    final service = pods;
    // While appd is away the apps stay as they were.
    if (service == null || !service.available) return;
    final now = {for (final a in service.apps) podAppId(a.packageId): a};
    for (final id in _podApps.keys.where((id) => !now.containsKey(id)).toList()) {
      _podApps.remove(id);
      _forgetPod(id);
    }
    for (final MapEntry(key: id, value: app) in now.entries) {
      final old = _podApps[id];
      _podApps[id] = app;
      if (old == null || old.name != app.name || old.iconPath != app.iconPath) {
        putApp(AppEntry(id: id, name: app.name, iconName: app.iconPath ?? 'application-x-executable'));
      }
      // Running since before this shell (re)started.
      if (app.isRunning && !runningApps.containsKey(id)) setRunState(id, AppRunState.running);
      if (!app.isRunning && (old?.isRunning ?? false)) _podGone(id);
    }
  }

  /// No instance left.
  void _podGone(String id) {
    _quitting.remove(id)?.cancel();
    _launchTimeouts.remove(id)?.cancel();
    if (!windows.any((w) => w.appId == id)) setRunState(id, null);
  }

  void _forgetPod(String id) {
    _quitting.remove(id)?.cancel();
    if (windows.any((w) => w.appId == id)) return; // its file is gone, it still runs
    setRunState(id, null);
    removeApp(id);
  }

  void _onPod(PodEvent e) {
    final id = podAppId(e.packageId);
    if (!_podApps.containsKey(id)) return;
    switch (e) {
      case PodStarting():
        if (!runningApps.containsKey(id)) setRunState(id, AppRunState.launching);
        _armLaunchTimeout(id);
      case PodLaunchFailed():
        if (!(_podApps[id]!.isRunning) && !windows.any((w) => w.appId == id)) _podGone(id);
      case PodExited() || PodRemoved():
        break; // _syncPods follows
    }
  }

  /// The last window of an app that is quitting closed: give it a moment to
  /// end by itself, then end it.
  void _finishQuit(String appId) {
    if (!_quitting.containsKey(appId) || windows.any((w) => w.appId == appId)) return;
    _quitting[appId]?.cancel();
    _quitting[appId] = Timer(quitGrace, () {
      _quitting.remove(appId);
      final app = _podApps[appId];
      // A window that came back (a "save first?" dialog) keeps it alive.
      if (app != null && !windows.any((w) => w.appId == appId)) pods?.stop(app.packageId);
    });
  }

  void _armLaunchTimeout(String appId) {
    // Give up the bounce if no window shows up.
    _launchTimeouts[appId]?.cancel();
    _launchTimeouts[appId] = Timer(const Duration(seconds: 20), () {
      _launchTimeouts.remove(appId);
      if (runningApps[appId] != AppRunState.launching) return;
      // An app without windows that does run keeps its dot.
      setRunState(appId, (_podApps[appId]?.isRunning ?? false) ? AppRunState.running : null);
    });
  }

  // ── overrides for client windows ────────────────────────────────────────

  @override
  void launch(String appId) {
    final pod = _podApps[appId];
    if (pod != null && !runningApps.containsKey(appId)) {
      setRunState(appId, AppRunState.launching);
      pods!.launch(pod.packageId);
      return;
    }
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
      final p = await Process.start(exec.first, exec.sublist(1), mode: ProcessStartMode.inheritStdio);
      _pidApp[p.pid] = appId;
      _armLaunchTimeout(appId);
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
    final pod = _podApps[appId];
    if (pod != null && runningApps[appId] == AppRunState.running && !windows.any((w) => w.appId == appId)) {
      pods!.launch(pod.packageId);
      return;
    }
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
    final pod = _podApps[appId];
    if (pod != null) _quitting[appId] = null;
    if (clients.isEmpty) {
      if (pod != null) {
        _quitting.remove(appId);
        pods!.stop(pod.packageId);
        return;
      }
      super.quit(appId);
      return;
    }
    for (final c in clients) {
      _invoke('close', {'id': c});
    }
  }

  @override
  void performMenuAction(String appId, String actionId) {
    final pod = _podApps[appId];
    if (actionId == 'new_window' && pod != null) {
      pods!.launch(pod.packageId);
      return;
    }
    final exec = appById(appId)?.exec;
    if (actionId == 'new_window' && exec != null && !dispatchToInProcessApp(appId, actionId)) {
      _spawn(appId, exec);
      return;
    }
    super.performMenuAction(appId, actionId);
  }

  /// Nobody touched anything for the time set with [setIdleTimeout].
  VoidCallback? onIdle;

  void setIdleTimeout(Duration? after) => _invoke('idle', {'seconds': after?.inSeconds ?? 0});

  /// While locked the compositor shows no client and gives it no input.
  void setLocked(bool locked) => _invoke('lock', {'locked': locked});

  /// Stop the compositor (ends the session).
  void shutdown() => _invoke('quit', null);

  @override
  void dispose() {
    pods?.removeListener(_syncPods);
    _podEvents?.cancel();
    for (final t in _quitting.values) {
      t?.cancel();
    }
    layout.dispose();
    for (final t in _launchTimeouts.values) {
      t.cancel();
    }
    _channel.setMethodCallHandler(null);
    super.dispose();
  }
}
