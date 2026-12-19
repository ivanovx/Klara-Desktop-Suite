import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'bus_client.dart';

/// An installed AppImage (the bus' AppCatalogItem).
@immutable
class PodApp {
  const PodApp({
    required this.packageId,
    required this.name,
    required this.filePath,
    this.version = '',
    this.iconPath,
    this.comment = '',
    this.categories = const [],
    this.mimeTypes = const [],
    this.instances = const {},
  });

  factory PodApp.fromJson(Map<String, Object?> j) => PodApp(
        packageId: j['package_id'] as String,
        name: j['name'] as String? ?? j['package_id'] as String,
        filePath: j['file_path'] as String? ?? '',
        version: j['version'] as String? ?? '',
        iconPath: j['icon_path'] as String?,
        comment: j['comment'] as String? ?? '',
        categories: [...?(j['categories'] as List?)?.cast<String>()],
        mimeTypes: [...?(j['mime_types'] as List?)?.cast<String>()],
        instances: {for (final i in (j['instances'] as List?) ?? const []) (i as Map)['instance_id'] as String},
      );

  final String packageId;
  final String name;
  final String filePath;
  final String version;

  /// Extracted icon (absolute path), if the image has one.
  final String? iconPath;
  final String comment;
  final List<String> categories;
  final List<String> mimeTypes;

  /// Ids of the running instances.
  final Set<String> instances;

  bool get isRunning => instances.isNotEmpty;

  PodApp _with(Set<String> instances) => PodApp(
      packageId: packageId, name: name, filePath: filePath, version: version, iconPath: iconPath, comment: comment, categories: categories, mimeTypes: mimeTypes, instances: instances);
}

/// An AppImage being copied into Applications.
@immutable
class PodInstall {
  const PodInstall(this.packageId, this.name, this.progress);

  final String packageId;
  final String name;

  /// 0 to 1.
  final double progress;
}

/// The shell's id for an installed AppImage.
String podAppId(String packageId) => 'pod.$packageId';

/// What happened to an app.
sealed class PodEvent {
  const PodEvent(this.packageId);
  final String packageId;
}

/// It is being started: the Dock icon bounces.
class PodStarting extends PodEvent {
  const PodStarting(super.packageId);
}

class PodExited extends PodEvent {
  const PodExited(super.packageId, this.instanceId);
  final String instanceId;
}

/// It did not start; [detail] is the end of its error output.
class PodLaunchFailed extends PodEvent {
  const PodLaunchFailed(super.packageId, this.reason, this.detail);
  final String reason;
  final String detail;
}

class PodRemoved extends PodEvent {
  const PodRemoved(super.packageId);
}

/// The app behind a cgroup made by appd, or null:
/// `…/app-klara.pod-<package_id>-<instance_id>.scope`.
({String packageId, String instanceId})? podOfCgroup(String cgroup) {
  final m = RegExp(r'/app-klara\.pod-(.+)-([0-9a-f]+)\.scope(?:/|$)').firstMatch(cgroup);
  return m == null ? null : (packageId: m[1]!, instanceId: m[2]!);
}

/// Live view of the installed apps. Connects by itself and keeps trying:
/// the shell works (without AppImages) while appd is not there.
class PodService extends ChangeNotifier {
  PodService({String? socket, this.retry = const Duration(seconds: 2)}) : _path = socket ?? BusClient.socketPath() {
    _connect();
  }

  final String _path;
  final Duration retry;
  BusClient? _bus;
  Timer? _retryTimer;
  bool _ready = false;
  bool _disposed = false;
  final Map<String, PodApp> _apps = {};
  final Map<String, PodInstall> _installs = {};
  final Set<String> _new = {};
  final StreamController<PodEvent> _events = StreamController.broadcast(sync: true);

  /// appd answers.
  bool get available => _ready;
  List<PodApp> get apps => List.unmodifiable(_apps.values);
  PodApp? app(String packageId) => _apps[packageId];
  PodApp? appAt(String path) {
    for (final a in _apps.values) {
      if (a.filePath == path) return a;
    }
    return null;
  }

  Stream<PodEvent> get events => _events.stream;

  /// Installs in progress, by package id.
  Map<String, PodInstall> get installs => Map.unmodifiable(_installs);

  /// Installed during this session and not opened yet.
  bool isNew(String packageId) => _new.contains(packageId);

  Future<void> _connect() async {
    try {
      final bus = await BusClient.connect(_path, _onNotice);
      if (_disposed) return bus.close();
      _bus = bus;
      unawaited(bus.done.then((_) => _lost()));
      await bus.subscribe(const ['app.*', 'catalog.*']);
      await _refresh();
    } on SocketException {
      _lost();
    } on BusException {
      // Closed while subscribing: done reports it.
    }
  }

  void _lost() {
    if (_disposed) return;
    _bus = null;
    _installs.clear();
    if (_ready) {
      _ready = false;
      notifyListeners();
    }
    _retryTimer?.cancel();
    _retryTimer = Timer(retry, _connect);
  }

  Future<void> _refresh() async {
    final bus = _bus;
    if (bus == null) return;
    try {
      final r = await bus.request('app.list') as Map;
      if (_disposed) return;
      _apps
        ..clear()
        ..addEntries([
          for (final j in r['apps'] as List) PodApp.fromJson((j as Map).cast<String, Object?>()),
        ].map((a) => MapEntry(a.packageId, a)));
      _ready = true;
      notifyListeners();
    } on BusException {
      // appd is not up yet; it announces itself with catalog.ready.
    }
  }

  void _onNotice(String topic, Object? payload) {
    if (_disposed) return;
    final p = payload is Map ? payload.cast<String, Object?>() : const <String, Object?>{};
    final id = p['package_id'] as String? ?? '';
    final instance = p['instance_id'] as String? ?? '';
    switch (topic) {
      case 'catalog.ready':
        _refresh();
      case 'app.installing':
        final total = (p['total'] as num?)?.toDouble() ?? 0;
        final done = (p['done'] as num?)?.toDouble() ?? 0;
        _installs[id] = PodInstall(id, p['name'] as String? ?? id, total <= 0 ? 0 : (done / total).clamp(0, 1));
        notifyListeners();
      case 'app.install_finished':
        _installs.remove(id);
        notifyListeners();
      case 'catalog.app_registered' || 'catalog.app_updated':
        _apps[id] = PodApp.fromJson(p);
        if (topic == 'catalog.app_registered') _new.add(id);
        notifyListeners();
      case 'catalog.app_removed':
        _new.remove(id);
        if (_apps.remove(id) == null) return;
        _events.add(PodRemoved(id));
        notifyListeners();
      case 'app.starting':
        if (_new.remove(id)) notifyListeners();
        _events.add(PodStarting(id));
      case 'app.bound':
        final a = _apps[id];
        if (a != null) _apps[id] = a._with({...a.instances, instance});
        notifyListeners();
      case 'app.exited':
        final a = _apps[id];
        if (a != null) _apps[id] = a._with({...a.instances}..remove(instance));
        _events.add(PodExited(id, instance));
        notifyListeners();
      case 'app.launch_failed':
        _events.add(PodLaunchFailed(id, p['reason'] as String? ?? '', p['detail'] as String? ?? ''));
    }
  }

  Future<Map<String, Object?>> _request(String topic, Map<String, Object?> payload) async {
    final bus = _bus;
    if (bus == null) throw const BusException('closed', 'The app service is not running.');
    return ((await bus.request(topic, payload)) as Map?)?.cast<String, Object?>() ?? const {};
  }

  /// Starts an instance on this session's Wayland display. Never throws:
  /// every failure is a [PodLaunchFailed] event.
  Future<void> launch(String packageId, {String? uri}) async {
    var reported = false;
    final sub = events.listen((e) => reported |= e is PodLaunchFailed && e.packageId == packageId);
    try {
      await _request('app.launch', {
        'package_id': packageId,
        'uri': ?uri,
        'wayland_display': ?Platform.environment['WAYLAND_DISPLAY'],
      });
    } on BusException catch (e) {
      // appd announces failed starts itself, before it answers.
      if (!reported && !_disposed) _events.add(PodLaunchFailed(packageId, e.code, e.message));
    } finally {
      await sub.cancel();
    }
  }

  /// Ends all instances: SIGTERM, then SIGKILL after three seconds.
  Future<void> stop(String packageId, {bool force = false}) async {
    try {
      await _request('app.stop', {'package_id': packageId, 'force': force});
    } on BusException catch (e) {
      if (e.code != 'not_running') debugPrint('[Pod] stop $packageId: $e');
    }
  }

  /// Copies the AppImage at [path] into Applications. Fails with
  /// `already_installed` (details: name, installed_version, new_version)
  /// unless [replace] is set.
  Future<PodApp> install(String path, {bool replace = false}) async =>
      PodApp.fromJson(await _request('app.install', {'source_path': path, 'replace': replace}));

  Future<void> uninstall(String packageId) => _request('app.uninstall', {'package_id': packageId});

  /// Tells the session which app a window belongs to.
  void windowOpened(int windowId, {required String packageId, required String instanceId}) =>
      _bus?.notice('window.opened', {'window_id': windowId, 'package_id': packageId, 'instance_id': instanceId});

  void windowClosed(int windowId) => _bus?.notice('window.closed', {'window_id': windowId});

  @override
  void dispose() {
    _disposed = true;
    _retryTimer?.cancel();
    _bus?.close();
    _events.close();
    super.dispose();
  }
}
