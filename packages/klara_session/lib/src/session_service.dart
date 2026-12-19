import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:klara_pod/klara_pod.dart';

import 'account.dart';

enum PowerAction { sleep, restart, shutdown }

/// Something asks for a password to make changes to the system (polkit).
@immutable
class AuthRequest {
  const AuthRequest({required this.id, required this.message, required this.user, required this.realName, this.action = ''});

  factory AuthRequest.fromJson(Map<String, Object?> j) => AuthRequest(
        id: j['id'] as String,
        action: j['action'] as String? ?? '',
        message: j['message'] as String? ?? '',
        user: j['user'] as String? ?? '',
        realName: j['real_name'] as String? ?? '',
      );

  final String id;

  /// polkit's action id, e.g. `org.freedesktop.login1.reboot`.
  final String action;
  final String message;
  final String user;
  final String realName;
}

/// The shell's view of sessiond. Connects by itself and keeps trying.
/// Requests throw [BusException]; its message is fit for showing.
class SessionService extends ChangeNotifier {
  SessionService({String? socket, this.retry = const Duration(seconds: 2)}) : _path = socket ?? BusClient.socketPath() {
    _connect();
  }

  final String _path;
  final Duration retry;
  BusClient? _bus;
  Timer? _timer;
  bool _ready = false;
  bool _disposed = false;

  Account? _account;
  Map<String, bool> _can = const {};
  List<Account> _accounts = const [];
  bool _canEdit = false;
  final List<AuthRequest> _auth = [];

  /// logind, a lid or sleep wants the screen locked.
  VoidCallback? onLockRequested;

  /// Unlocked from outside (`loginctl unlock-session`).
  VoidCallback? onUnlocked;

  bool get available => _ready;
  Account? get account => _account;
  List<Account> get accounts => _accounts;

  /// Accounts can be changed (AccountsService is installed).
  bool get canEditAccounts => _canEdit;
  bool can(PowerAction a) => _can[a.name] ?? false;

  /// Open password questions, oldest first.
  List<AuthRequest> get authRequests => List.unmodifiable(_auth);

  Future<void> _connect() async {
    try {
      final bus = await BusClient.connect(_path, _onNotice);
      if (_disposed) return bus.close();
      _bus = bus;
      unawaited(bus.done.then((_) => _lost()));
      await bus.subscribe(const ['session.*', 'account.*']);
      await _refresh();
    } on SocketException {
      _lost();
    } on BusException {
      // Closed meanwhile: done reports it.
    }
  }

  void _lost() {
    if (_disposed) return;
    _bus = null;
    _ready = false;
    _auth.clear();
    notifyListeners();
    _timer?.cancel();
    _timer = Timer(retry, _connect);
  }

  Future<void> _refresh() async {
    try {
      final info = await _request('session.info');
      final list = await _request('account.list');
      if (_disposed) return;
      final me = info['account'] as Map?;
      _account = me == null ? null : Account.fromJson(me.cast<String, Object?>());
      _can = ((info['can'] as Map?) ?? const {}).cast<String, bool>();
      _auth
        ..clear()
        ..addAll([for (final a in (info['auth'] as List?) ?? const []) AuthRequest.fromJson((a as Map).cast<String, Object?>())]);
      _accounts = [for (final a in (list['accounts'] as List?) ?? const []) Account.fromJson((a as Map).cast<String, Object?>())];
      _canEdit = list['can_edit'] == true;
      _ready = true;
      notifyListeners();
    } on BusException {
      // sessiond is not up yet; it announces itself with session.ready.
    }
  }

  void _onNotice(String topic, Object? payload) {
    if (_disposed) return;
    final p = payload is Map ? payload.cast<String, Object?>() : const <String, Object?>{};
    switch (topic) {
      case 'session.ready' || 'account.changed':
        _refresh();
      case 'session.lock_requested':
        onLockRequested?.call();
      case 'session.unlocked':
        onUnlocked?.call();
      case 'session.auth_requested':
        final a = AuthRequest.fromJson(p);
        if (!_auth.any((x) => x.id == a.id)) _auth.add(a);
        notifyListeners();
      case 'session.auth_finished':
        _auth.removeWhere((a) => a.id == p['id']);
        notifyListeners();
    }
  }

  Future<Map<String, Object?>> _request(String topic, [Map<String, Object?> payload = const {}]) async {
    final bus = _bus;
    if (bus == null) throw const BusException('closed', 'The session service is not running.');
    return (await bus.request(topic, payload) as Map?)?.cast<String, Object?>() ?? const {};
  }

  Future<void> _do(String topic, [Map<String, Object?> payload = const {}]) async {
    await _request(topic, payload);
  }

  /// Tells the system that the screen is covered now.
  Future<void> locked() => _do('session.lock');

  /// Checks my password; completes when it is right.
  Future<void> unlock(String password) => _do('session.unlock', {'password': password});

  Future<void> power(PowerAction a) => _do('session.power', {'action': a.name});

  Future<void> answerAuth(AuthRequest a, String password) => _do('session.auth_respond', {'id': a.id, 'password': password});
  Future<void> cancelAuth(AuthRequest a) => _do('session.auth_respond', {'id': a.id, 'cancel': true});

  Future<void> updateAccount(String userName, {String? realName, String? icon, bool? admin, bool? autoLogin}) => _do(
      'account.update', {'user_name': userName, 'real_name': ?realName, 'icon': ?icon, 'admin': ?admin, 'auto_login': ?autoLogin});

  /// [old] is needed for my own account.
  Future<void> setPassword(String userName, {String old = '', required String password}) =>
      _do('account.set_password', {'user_name': userName, 'old_password': old, 'password': password});

  Future<void> createAccount({required String userName, required String realName, required String password, bool admin = false}) =>
      _do('account.create', {'user_name': userName, 'real_name': realName, 'password': password, 'admin': admin});

  Future<void> deleteAccount(String userName, {required bool deleteFiles}) =>
      _do('account.delete', {'user_name': userName, 'delete_files': deleteFiles});

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _bus?.close();
    super.dispose();
  }
}
