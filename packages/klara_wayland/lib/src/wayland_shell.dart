import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';
import 'package:klara_core/klara_core.dart';
import 'package:klara_pod/klara_pod.dart';

import 'client_pictures.dart';
import 'client_surface.dart';

/// Height of the server-side chrome above a client's content: the 52 px
/// title bar plus its 1 px divider (see Sora's `SimWindow`). None in
/// fullscreen and for a client that draws its own title bar.
const double kClientTitleBarHeight = 53;

/// What a client told about its window.
class _Client {
  bool ownTitle = false;
  int? parent;
  Size min = Size.zero;

  /// 0 = no limit.
  Size max = Size.zero;

  /// Edge or corner of a resize the client began, centre for a move.
  Alignment? drag;

  void readLimits(Map<String, Object?> a) {
    double n(String k) => (a[k] as num?)?.toDouble() ?? 0;
    min = Size(n('minWidth'), n('minHeight'));
    max = Size(n('maxWidth'), n('maxHeight'));
  }
}

/// [ShellController] backed by the Klara compositor.
///
/// Shell-drawn apps (Finder) and apps without [AppEntry.exec] behave exactly
/// like in [SimulatedShell]. Wayland clients become [ShellWindow]s whose
/// content is a [ClientSurface]; the compositor is told where they are and
/// which of them the shell paints itself ([ClientLayout]), which size to use (`configure`), their state and which
/// one has keyboard focus.
///
/// Protocol: see `klara/src/shell.cc` (channel `klara/shell`, JSON method codec).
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
    layout = ClientLayout(
      onLayout: (l) => _invoke('layout', l),
      order: _stackRank,
      pictures: pictures,
      rankOfWindow: _rankOfWindow,
      framesAbove: _framesAbove,
      takesPointer: () => !shellTakesKeyboard,
    );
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


  /// What the clients look like, for where the shell draws them itself.
  late final ClientPictures pictures = ClientPictures(onRemoved: (id) => _invoke('forget', {'id': id}));

  /// Reports client rects to the compositor after each frame.
  late final ClientLayout layout;

  final Map<int, int> _clientToWindow = {};
  final Map<int, int> _windowToClient = {};
  final Map<int, _Client> _clients = {};

  /// Client behind a window that closes just now.
  final Map<int, int> _closing = {};

  /// Content size last asked for with `configure`, and when.
  final Map<int, Size> _requested = {};
  final Map<int, DateTime> _requestedAt = {};
  final Map<int, (bool, bool)> _sentState = {};

  /// Apps started by [launch], by process id.
  final Map<int, String> _pidApp = {};
  final Map<String, Timer> _launchTimeouts = {};
  int? _sentFocus = -1;

  final Map<String, Timer> _attention = {};
  double _scale = 1;
  Rect _baseArea = Rect.zero;
  EdgeInsets _reserved = EdgeInsets.zero;
  (Rect, bool)? _sentArea;

  /// The compositor's client id behind a shell window, if it is a client.
  int? clientIdOf(int windowId) => _windowToClient[windowId];

  bool isClientWindow(int windowId) => _windowToClient.containsKey(windowId);

  _Client? _clientOf(int windowId) => _clients[_windowToClient[windowId]];

  @override
  bool hasOwnTitleBar(int windowId) => _clientOf(windowId)?.ownTitle ?? false;

  @override
  int? parentOf(int windowId) => _clientToWindow[_clientOf(windowId)?.parent];

  @override
  SizeLimits sizeLimits(int windowId) {
    final c = _clientOf(windowId);
    if (c == null) return super.sizeLimits(windowId);
    final bar = c.ownTitle ? 0.0 : kClientTitleBarHeight;
    final minW = math.max(c.min.width, 160.0), minH = math.max(c.min.height, 60.0);
    return SizeLimits(
      min: Size(minW, minH + bar),
      max: Size(c.max.width <= 0 ? double.infinity : math.max(minW, c.max.width),
          c.max.height <= 0 ? double.infinity : math.max(minH, c.max.height) + bar),
    );
  }

  /// Height of the shell's title bar above the content of [w]. A client that
  /// fills the screen gets all of it.
  double _barOf(ShellWindow w) => w.fullscreen || hasOwnTitleBar(w.id) ? 0 : kClientTitleBarHeight;

  /// The drag a client gave to the shell ([Alignment.center]: move the
  /// window, else the edge that is pulled), until [endClientDrag].
  Alignment? clientDrag(int clientId) => _clients[clientId]?.drag;

  void endClientDrag(int clientId) => _clients[clientId]?.drag = null;

  // ── attention, scale, panels of other programs ───────────────────────────

  @override
  Set<String> get attentionApps => _attention.keys.toSet();

  void _requestAttention(String appId) {
    if (appId == focusedAppId || _attention.containsKey(appId)) return;
    // A few hops, not an endless dance.
    _attention[appId] = Timer(const Duration(seconds: 3), () {
      _attention.remove(appId);
      notifyListeners();
    });
    notifyListeners();
  }

  /// Physical pixels per logical one.
  double get scale => _scale;
  void setScale(double scale) {
    _scale = scale;
    _invoke('setScale', {'scale': scale});
    notifyListeners();
  }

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

  // ── compositor → shell ───────────────────────────────────────────────────

  Future<void> _hello() async {
    try {
      final screen = await _channel.invokeMethod<Object?>('hello');
      if (screen is Map) _scale = (screen['scale'] as num?)?.toDouble() ?? _scale;
      layout.invalidate();
    } on MissingPluginException {
      debugPrint('[WaylandShell] not running under Klara');
    }
  }

  // ── keyboard ─────────────────────────────────────────────────────────────

  /// A key switched to another of the layouts.
  void Function(int group)? onKeyboardGroup;

  /// Layouts, options and repeat for every keyboard. False when xkb does not
  /// know the layout; the keyboard then stays as it was.
  Future<bool> configureKeyboard({required String layouts, required String variants, required String options, required int rate, required int delay}) =>
      sendKeyboard(_channel, layouts: layouts, variants: variants, options: options, rate: rate, delay: delay);

  Future<void> selectKeyboardGroup(int group) async => _invoke('keyboardGroup', {'group': group});

  /// For the login screen, which has no shell.
  static Future<bool> sendKeyboard(MethodChannel channel, {required String layouts, required String variants, required String options, required int rate, required int delay}) async {
    try {
      final r = await channel.invokeMethod<Object?>('keyboard', {'layouts': layouts, 'variants': variants, 'options': options, 'rate': rate, 'delay': delay});
      return r is Map && r['ok'] == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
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
      case 'keyboardGroup':
        onKeyboardGroup?.call((a['group'] as num).toInt());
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
      case 'reserved':
        double side(String k) => (a[k] as num?)?.toDouble() ?? 0;
        _reserved = EdgeInsets.fromLTRB(side('left'), side('top'), side('right'), side('bottom'));
        if (!_baseArea.isEmpty) setScreen(screenSize, _baseArea);
      case 'requestMaximize':
        final w = windowById(_windowToClientInverse(id) ?? -1);
        if (w != null && a['on'] != w.zoomed) toggleZoom(w.id);
      case 'requestFullscreen':
        final w = windowById(_windowToClientInverse(id) ?? -1);
        if (w != null && a['on'] != w.fullscreen) toggleFullscreen(w.id);
      case 'requestMove':
        _clients[id]?.drag = Alignment.center;
      case 'requestResize':
        _clients[id]?.drag = Alignment((a['x'] as num).toDouble(), (a['y'] as num).toDouble());
      case 'limits':
        _clients[id]?.readLimits(a);
        notifyListeners();
      case 'frame':
        _frame(id, a['ownTitle'] == true);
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
    final client = _Client()
      ..ownTitle = a['ownTitle'] == true
      ..parent = (a['parent'] as num?)?.toInt()
      ..readLimits(a);
    final bar = client.ownTitle ? 0.0 : kClientTitleBarHeight;
    if (w <= 0 || h <= 0) {
      w = 760;
      h = 470;
    }
    final area = workArea;
    // No larger than the free part of the screen, if the client can shrink.
    final size = Size(
      math.max(math.min(w, area.width), client.min.width),
      math.max(math.min(h + bar, area.height), client.min.height + bar),
    );
    // A dialog appears over its window, the rest one beside the other.
    final over = windowById(_clientToWindow[client.parent] ?? -1)?.rect;
    final cascade = over != null ? 0.0 : (_clientToWindow.length % 8) * 30.0;
    final x = over != null ? over.center.dx - size.width / 2 : area.center.dx - size.width / 2 + cascade;
    final y = over != null
        ? over.top + math.max(0, (over.height - size.height) / 3)
        : area.top + (area.height - size.height) / 3 + cascade;
    double fit(double v, double lo, double hi) => math.max(lo, math.min(v, hi));
    final rect = Offset(
          fit(x, area.left, over != null ? area.right - size.width : area.right - 100),
          fit(y, area.top, over != null ? area.bottom - size.height : area.bottom - 60),
        ) &
        size;
    // Register the mapping first: openWindow notifies listeners.
    final windowId = nextWindowId;
    _clientToWindow[clientId] = windowId;
    _clients[clientId] = client;
    _windowToClient[windowId] = clientId;
    _requested[clientId] = committed;
    layout.clientMapped(clientId);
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
    if (layout.clientUnmapped(clientId)) _closing[windowId] = clientId;
    super.closeWindow(windowId);
    _closing.remove(windowId);
    _clients.remove(clientId);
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

  /// The client takes over its title bar or leaves it to the shell. The
  /// window keeps its size, its content changes.
  void _frame(int clientId, bool ownTitle) {
    final c = _clients[clientId];
    if (c == null || c.ownTitle == ownTitle) return;
    c.ownTitle = ownTitle;
    notifyListeners();
  }

  void _geometry(int clientId, double cw, double ch) {
    final windowId = _clientToWindow[clientId];
    final w = windowId == null ? null : windowById(windowId);
    if (w == null) return;
    // While a resize is in flight the client still commits older sizes;
    // only adopt sizes the client chose on its own (min/max, fixed size).
    final at = _requestedAt[clientId];
    if (at != null && DateTime.now().difference(at) < const Duration(milliseconds: 400)) return;
    if (w.fullscreen) return;
    final want = Size(cw, ch + _barOf(w));
    if ((w.rect.size.width - want.width).abs() < 1 && (w.rect.size.height - want.height).abs() < 1) return;
    _requested[clientId] = Size(cw, ch);
    updateWindow(w.copyWith(rect: w.rect.topLeft & want));
  }

  // ── shell → compositor ───────────────────────────────────────────────────

  int _stackRank(int clientId) {
    final windowId = _clientToWindow[clientId];
    return windowId == null ? -1 : _rankOfWindow(windowId);
  }

  int _rankOfWindow(int windowId) => windows.indexWhere((w) => w.id == windowId);

  /// Windows over a client, with the grips along their edges.
  List<Rect> _framesAbove(int clientId) => [
        for (final w in windows.skip(_stackRank(clientId) + 1))
          if (!w.minimized && w.space == currentSpace) w.rect.inflate(w.fullscreen ? 0 : 6),
      ];

  /// Gets the current content of client windows among [windowIds] ready to be
  /// painted, before an animation takes them. Null if there is none to wait
  /// for.
  Future<void>? prepareContent(Iterable<int> windowIds) {
    final clients = [for (final id in windowIds) ?(_windowToClient[id] ?? _closing[id])];
    return clients.isEmpty ? null : layout.prepare(clients);
  }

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
    _attention.remove(focusedAppId)?.cancel();
    _syncWorkArea();
    for (final w in windows) {
      final c = _windowToClient[w.id];
      if (c == null) continue;
      final content = Size(w.rect.width, w.rect.height - _barOf(w));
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
      final top = focusedWindow;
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

  /// Lets a program prove to xdg-activation that the user asked for it.
  Future<String?> activationToken() async {
    final t = await _channel.invokeMethod<Object?>('activationToken').catchError((Object _) => null);
    return t is String && t.isNotEmpty ? t : null;
  }

  Future<void> _spawn(String appId, List<String> exec) async {
    try {
      final token = await activationToken();
      final p = await Process.start(
        exec.first,
        exec.sublist(1),
        mode: ProcessStartMode.inheritStdio,
        environment: {
          if (token != null) ...{'XDG_ACTIVATION_TOKEN': token, 'DESKTOP_STARTUP_ID': token},
        },
      );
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
    for (final t in _attention.values) {
      t.cancel();
    }
    layout.dispose();
    pictures.dispose();
    for (final t in _launchTimeouts.values) {
      t.cancel();
    }
    _channel.setMethodCallHandler(null);
    super.dispose();
  }
}
