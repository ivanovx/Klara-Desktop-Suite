import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:klara_core/klara_core.dart';
import 'package:klara_finder/klara_finder.dart';
import 'package:klara_pod/klara_pod.dart';
import 'package:klara_session/klara_session.dart';
import 'package:klara_wayland/klara_wayland.dart';

/// Ways to leave the desktop.
enum Leave {
  logout('Log Out', 'log out'),
  restart('Restart', 'restart'),
  shutdown('Shut Down', 'shut down');

  const Leave(this.button, this.verb);
  final String button;
  final String verb;
}

/// A question or message of the session itself.
class SessionDialog {
  SessionDialog({required this.title, this.message, required this.buttons, this.leave});

  final String title;
  final String? message;

  /// The last one is the default, the first one is also Esc.
  final List<String> buttons;

  /// Set for "Are you sure you want to …", which counts down.
  final Leave? leave;
  final Completer<int> _answer = Completer();

  void answer(int i) {
    if (!_answer.isCompleted) _answer.complete(i);
  }
}

/// Lock, log out, restart, shut down, and opening again what was open.
class SessionController extends ChangeNotifier {
  SessionController({required this.shell, required this.finder, required this.service, this.pods, required this.endSession, Directory? stateDir, this.patience = const Duration(seconds: 12)})
      : _dir = stateDir ?? _defaultDir() {
    service
      ..onLockRequested = lock
      ..onUnlocked = _unlocked
      ..addListener(_onService);
    _load();
    final s = shell;
    if (s is WaylandShell) s.onIdle = lock;
    _applyIdle();
  }

  final SimulatedShell shell;
  final FinderService finder;
  final SessionService service;
  final PodService? pods;

  /// Ends the compositor, and with it the login session.
  final VoidCallback endSession;

  /// How long apps may take to close before we say who is in the way.
  final Duration patience;
  final Directory _dir;

  static Directory _defaultDir() {
    final env = Platform.environment;
    final state = env['XDG_STATE_HOME'] ?? '';
    return Directory('${state.isNotEmpty ? state : '${env['HOME']}/.local/state'}/klara');
  }

  bool _locked = false;
  bool get locked => _locked;
  SessionDialog? _dialog;
  SessionDialog? get dialog => _dialog;
  bool _leaving = false;

  /// "Reopen windows when logging back in".
  bool reopen = true;

  /// Minutes without input before the screen locks; 0 = never.
  int lockAfter = 10;

  // ── preferences ──────────────────────────────────────────────────────────

  File get _prefs => File('${_dir.path}/session.json');
  File get _open => File('${_dir.path}/open-apps.json');

  Map<String, Object?> _readJson(File f) {
    try {
      return (jsonDecode(f.readAsStringSync()) as Map).cast<String, Object?>();
    } catch (_) {
      return const {};
    }
  }

  void _writeJson(File f, Map<String, Object?> m) {
    try {
      _dir.createSync(recursive: true);
      f.writeAsStringSync(jsonEncode(m));
    } on FileSystemException catch (e) {
      debugPrint('[Session] ${e.message}');
    }
  }

  void _load() {
    final m = _readJson(_prefs);
    reopen = m['reopen'] as bool? ?? true;
    lockAfter = (m['lock_after'] as num?)?.toInt() ?? 10;
  }

  void setPrefs({bool? reopen, int? lockAfter}) {
    this.reopen = reopen ?? this.reopen;
    this.lockAfter = lockAfter ?? this.lockAfter;
    _writeJson(_prefs, {'reopen': this.reopen, 'lock_after': this.lockAfter});
    if (lockAfter != null) _applyIdle();
    notifyListeners();
  }

  void _applyIdle() {
    final s = shell;
    if (s is WaylandShell) s.setIdleTimeout(lockAfter <= 0 || _awake ? null : Duration(minutes: lockAfter));
  }

  bool _awake = false;

  /// A program needs the screen (a film, a call): no locking by itself.
  set awake(bool v) {
    if (v == _awake) return;
    _awake = v;
    _applyIdle();
  }

  /// As if the user had touched something: the wait starts again.
  void userActive() => _applyIdle();

  // ── lock ─────────────────────────────────────────────────────────────────

  /// Covers the screen until the password is typed.
  void lock() {
    if (_locked) return;
    if (!service.available || service.account == null) {
      // Nothing could check the password: do not lock anybody out.
      tell('The screen can’t be locked.', 'The session service (sessiond) is not running.');
      return;
    }
    _locked = true;
    final s = shell;
    if (s is WaylandShell) s.setLocked(true); // clients disappear at once
    shell.setModal(this, true);
    notifyListeners();
    // Sleep waits for this: say it only when the lock screen is drawn.
    WidgetsBinding.instance
      ..addPostFrameCallback((_) => service.locked().catchError((Object e) => debugPrint('[Session] $e')))
      ..scheduleFrame();
  }

  /// Returns what to show, or null when unlocked.
  Future<String?> unlock(String password) async {
    try {
      await service.unlock(password);
    } on BusException catch (e) {
      return e.message;
    }
    _unlocked();
    return null;
  }

  void _unlocked() {
    if (!_locked) return;
    _locked = false;
    final s = shell;
    if (s is WaylandShell) s.setLocked(false);
    _syncModal();
    notifyListeners();
    _applyIdle();
  }

  // ── dialogs ──────────────────────────────────────────────────────────────

  void _onService() {
    _syncModal();
    notifyListeners();
  }

  void _syncModal() => shell.setModal(this, _locked || _dialog != null || service.authRequests.isNotEmpty);

  Future<int> _ask(SessionDialog d) async {
    _dialog?.answer(0);
    _dialog = d;
    _syncModal();
    notifyListeners();
    final r = await d._answer.future;
    if (_dialog == d) {
      _dialog = null;
      _syncModal();
      notifyListeners();
    }
    return r;
  }

  Future<void> tell(String title, [String? message]) => _ask(SessionDialog(title: title, message: message, buttons: const ['OK']));

  // ── leaving ──────────────────────────────────────────────────────────────

  Future<void> sleep() async {
    if (!service.can(PowerAction.sleep)) return tell('This computer can’t sleep.');
    await _power(PowerAction.sleep);
  }

  Future<bool> _power(PowerAction a) async {
    try {
      await service.power(a);
      return true;
    } on BusException catch (e) {
      await tell('The computer can’t ${a == PowerAction.shutdown ? 'shut down' : a.name}.', e.message);
      return false;
    }
  }

  /// Asks, closes every app (they may still ask to save), then leaves. Any
  /// app that stays open stops it.
  Future<void> leave(Leave how) async {
    if (_leaving || _locked) return;
    final power = switch (how) { Leave.logout => null, Leave.restart => PowerAction.restart, Leave.shutdown => PowerAction.shutdown };
    if (power != null && !service.can(power)) {
      return tell('The computer can’t ${how.verb} from here.', service.available ? null : 'The session service (sessiond) is not running.');
    }
    _leaving = true;
    try {
      final ok = await _ask(SessionDialog(
        title: 'Are you sure you want to ${how.verb}${how == Leave.logout ? '' : ' your computer'} now?',
        buttons: ['Cancel', how.button],
        leave: how,
      ));
      if (ok != 1) return;
      final open = _snapshot();
      if (!await _closeApps(how)) return;
      if (reopen) {
        _writeJson(_open, open);
      } else if (_open.existsSync()) {
        _open.deleteSync();
      }
      if (power == null) {
        endSession();
      } else if (!await _power(power) && _open.existsSync()) {
        _open.deleteSync(); // we stay
      }
    } finally {
      _leaving = false;
    }
  }

  Iterable<String> get _appIds => shell.runningApps.keys.where((id) => !(shell.appById(id)?.persistent ?? false));

  Map<String, Object?> _snapshot() => {
        'apps': [..._appIds],
        'folders': [
          for (final w in shell.windows)
            if (w.appId == finderAppId) finder.stateFor(w.id).path,
        ],
      };

  Future<bool> _closeApps(Leave how) async {
    final ids = _appIds.toList();
    for (final id in ids) {
      shell.quit(id);
    }
    Iterable<String> left() => ids.where((id) => shell.runningApps.containsKey(id));
    final end = DateTime.now().add(patience);
    while (left().isNotEmpty && DateTime.now().isBefore(end)) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    // An app with a window asks something; one without has nothing to lose.
    final waiting = left().where((id) => shell.windows.any((w) => w.appId == id)).toList();
    if (waiting.isEmpty) return true;
    final name = shell.appById(waiting.first)?.name ?? waiting.first;
    final b = await _ask(SessionDialog(
      title: '“$name” is still open.',
      message: 'It may be waiting for you to save your work. If you ${how.verb} anyway, unsaved changes are lost.',
      buttons: ['Cancel', '${how.button} Anyway'],
    ));
    return b == 1;
  }

  // ── opening again ────────────────────────────────────────────────────────

  /// Opens what was open at the last log out, once.
  Future<void> restore() async {
    if (!_open.existsSync()) return;
    final m = _readJson(_open);
    try {
      _open.deleteSync(); // an app that brings the session down is not tried twice
    } on FileSystemException {
      return;
    }
    final folders = ((m['folders'] as List?) ?? const []).whereType<String>().where((p) => Directory(p).existsSync()).toList();
    for (final w in shell.windows.where((w) => w.appId == finderAppId).toList()) {
      shell.closeWindow(w.id);
    }
    folders.forEach(finder.openFolder);
    final wanted = ((m['apps'] as List?) ?? const []).whereType<String>().toSet();
    final end = DateTime.now().add(const Duration(seconds: 20));
    while (wanted.isNotEmpty && !_disposed) {
      // AppImages appear once appd answers.
      for (final id in wanted.where((id) => shell.appById(id) != null).toList()) {
        wanted.remove(id);
        shell.launch(id);
      }
      if (wanted.isEmpty || DateTime.now().isAfter(end)) break;
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
  }

  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    service.removeListener(_onService);
    super.dispose();
  }
}
