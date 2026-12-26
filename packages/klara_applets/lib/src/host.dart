import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'applet.dart';

/// Owns the applets: their order, which of them show, and what they remember
/// (`~/.config/klara/applets.json`).
class AppletHost extends ChangeNotifier implements AppletContext {
  AppletHost(List<Applet> applets, {File? file, this.onOpenSettings, this.saveDelay = const Duration(milliseconds: 300)})
      : _file = file ?? defaultFile() {
    _load();
    final rank = {for (final (i, id) in _order.indexed) id: i};
    // Applets that are new since the order was saved keep their usual place:
    // after the one they follow by default.
    _applets = [];
    final known = applets.where((a) => rank.containsKey(a.id)).toList()..sort((a, b) => rank[a.id]! - rank[b.id]!);
    _applets.addAll(known);
    for (final (i, a) in applets.indexed) {
      if (rank.containsKey(a.id)) continue;
      final before = applets.take(i).map((x) => x.id).toSet();
      final at = _applets.lastIndexWhere((x) => before.contains(x.id));
      _applets.insert(at + 1, a);
    }
    for (final a in _applets) {
      a.attach(this);
      a.addListener(notifyListeners);
    }
  }

  static File defaultFile() {
    final env = Platform.environment;
    final config = env['XDG_CONFIG_HOME'] ?? '';
    return File('${config.isNotEmpty ? config : '${env['HOME']}/.config'}/klara/applets.json');
  }

  final File _file;
  final Duration saveDelay;

  /// Opens System Settings at a page.
  void Function(String page)? onOpenSettings;

  /// Set by the Pane: opens an applet's panel.
  void Function(String applet)? onOpenPanel;

  /// Set by the desktop: the level shown in the middle of the screen.
  void Function(Object glyph, double level)? onLevel;

  late final List<Applet> _applets;
  List<String> _order = const [];
  Map<String, Map<String, Object?>> _prefs = {};
  Timer? _save;

  @override
  List<Applet> get applets => List.unmodifiable(_applets);

  /// One that comes later (a program's status item). It goes where it was the
  /// last time, else before [before], else to the left end.
  void add(Applet a, {String? before}) {
    final rank = _order.indexOf(a.id);
    int at;
    if (rank >= 0) {
      at = _applets.indexWhere((x) => _order.indexOf(x.id) > rank);
      if (at < 0) at = _applets.length;
    } else {
      at = before == null ? 0 : _applets.indexWhere((x) => x.id == before);
      if (at < 0) at = 0;
    }
    _applets.insert(at, a);
    a
      ..attach(this)
      ..addListener(notifyListeners);
    notifyListeners();
  }

  /// Takes [id] away for now; its place and preferences are kept.
  void remove(String id) {
    final a = byId(id);
    if (a == null) return;
    _applets.remove(a);
    a
      ..removeListener(notifyListeners)
      ..dispose();
    notifyListeners();
  }

  /// The order to remember: also of those not here now, each after the one
  /// it followed.
  List<String> _fullOrder() {
    final out = [for (final a in _applets) a.id];
    for (final (i, id) in _order.indexed) {
      if (!out.contains(id)) out.insert(i == 0 ? 0 : out.indexOf(_order[i - 1]) + 1, id);
    }
    return out;
  }

  Applet? byId(String id) => _applets.where((a) => a.id == id).firstOrNull;

  /// The ones with a place in the Pane now, left to right.
  List<Applet> get visible => [
        for (final a in _applets)
          if (a.available && switch (a.show) { AppletShow.always => true, AppletShow.whenActive => a.active, AppletShow.never => false }) a,
      ];

  /// Puts [id] right before [before] (null = at the end).
  void move(String id, {String? before}) {
    final a = byId(id);
    if (a == null || id == before) return;
    final was = _applets.indexOf(a);
    _applets.removeAt(was);
    final at = before == null ? -1 : _applets.indexWhere((x) => x.id == before);
    _applets.insert(at < 0 ? _applets.length : at, a);
    if (_applets.indexOf(a) == was) return;
    _order = _fullOrder();
    _dirty();
  }

  // ── context ──────────────────────────────────────────────────────────────

  @override
  Object? read(String applet, String key) => _prefs[applet]?[key];

  @override
  void write(String applet, String key, Object? value) {
    final m = _prefs[applet] ??= {};
    value == null ? m.remove(key) : m[key] = value;
    _dirty();
  }

  @override
  void openPanel(String applet) => onOpenPanel?.call(applet);
  @override
  void openSettings(String page) => onOpenSettings?.call(page);
  @override
  void showLevel(Object glyph, double level) => onLevel?.call(glyph, level);

  // ── file ─────────────────────────────────────────────────────────────────

  void _load() {
    try {
      final m = jsonDecode(_file.readAsStringSync()) as Map;
      _order = [for (final x in m['order'] as List? ?? const []) if (x is String) x];
      _prefs = {
        for (final e in (m['applets'] as Map? ?? const {}).entries)
          if (e.value is Map) e.key as String: (e.value as Map).cast<String, Object?>(),
      };
    } catch (_) {
      // None yet, or damaged: the defaults.
    }
  }

  void _dirty() {
    _save ??= Timer(saveDelay, flush);
    notifyListeners();
  }

  /// Writes now what waits to be written.
  void flush() {
    if (_save == null) return;
    _save!.cancel();
    _save = null;
    try {
      _file.parent.createSync(recursive: true);
      final tmp = File('${_file.path}.new')
        ..writeAsStringSync(const JsonEncoder.withIndent('  ').convert({
          'order': _fullOrder(),
          'applets': _prefs,
        }));
      tmp.renameSync(_file.path);
    } on FileSystemException catch (e) {
      debugPrint('[Applets] ${e.message}');
    }
  }

  @override
  void dispose() {
    flush();
    for (final a in _applets) {
      a.removeListener(notifyListeners);
      a.dispose();
    }
    super.dispose();
  }
}
