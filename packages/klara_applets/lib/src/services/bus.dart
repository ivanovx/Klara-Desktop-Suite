import 'dart:async';

import 'package:dbus/dbus.dart';
import 'package:flutter/foundation.dart';

typedef Props = Map<String, DBusValue>;

/// A live copy of what a D-Bus service has: objects → interfaces →
/// properties. Follows the service when it stops and starts again.
///
/// With [objects] null the service has an ObjectManager at [root]; otherwise
/// only those objects and interfaces are followed (`timedate1`, UPower …).
class BusMirror extends ChangeNotifier {
  BusMirror(this.client, this.service, {this.root = '/', this.objects, this.onDemand = false}) {
    _start();
  }

  final DBusClient client;
  final String service;
  final String root;
  final Map<String, List<String>>? objects;

  /// The service leaves when nobody needs it and comes back when called:
  /// its absence means nothing.
  final bool onDemand;

  final Map<String, Map<String, Props>> _tree = {};
  final List<StreamSubscription<Object?>> _subs = [];
  final _signals = StreamController<DBusSignal>.broadcast(sync: true);
  bool _running = false;
  bool _disposed = false;
  bool _notifying = false;
  int _generation = 0;

  /// The service answers.
  bool get running => _running;

  /// Signals other than property and object changes.
  Stream<DBusSignal> get signals => _signals.stream;

  Map<String, Map<String, Props>> get tree => _tree;
  Props? props(String path, String interface) => _tree[path]?[interface];

  /// Objects that have [interface].
  Iterable<String> having(String interface) => _tree.entries.where((e) => e.value.containsKey(interface)).map((e) => e.key);

  Future<void> _start() async {
    void dead(Object e) => _stop(); // no bus, or it went away
    try {
      await client.ping(); // is there a bus at all?
      if (_disposed) return;
      _subs.add(client.nameOwnerChanged.where((e) => e.name == service).listen((e) {
        if (e.newOwner != null) {
          _read();
        } else if (!onDemand) {
          _stop();
        }
      }, onError: dead));
      _subs.add(DBusRemoteObjectManager(client, name: service, path: DBusObjectPath(root)).signals.listen(_onSignal, onError: dead));
      await _read();
    } catch (e) {
      dead(e);
    }
  }

  Future<void> _read() async {
    final gen = ++_generation;
    try {
      final Map<String, Map<String, Props>> next;
      if (objects == null) {
        final all = await DBusRemoteObjectManager(client, name: service, path: DBusObjectPath(root)).getManagedObjects();
        next = {for (final e in all.entries) e.key.value: {for (final i in e.value.entries) i.key: {...i.value}}};
      } else {
        next = {};
        for (final e in objects!.entries) {
          for (final i in e.value) {
            (next[e.key] ??= {})[i] = {...await DBusRemoteObject(client, name: service, path: DBusObjectPath(e.key)).getAllProperties(i)};
          }
        }
      }
      if (gen != _generation || _disposed) return;
      _tree
        ..clear()
        ..addAll(next);
      _running = true;
      _changed();
    } catch (e) {
      if (gen == _generation) _stop();
    }
  }

  /// Reads everything again.
  Future<void> refresh() => _read();

  void _stop() {
    _generation++;
    if (!_running && _tree.isEmpty) return;
    _running = false;
    _tree.clear();
    _changed();
  }

  void _onSignal(DBusSignal s) {
    switch (s) {
      case DBusObjectManagerInterfacesAddedSignal():
        if (objects != null) return;
        final o = _tree[s.changedPath.value] ??= {};
        s.interfacesAndProperties.forEach((i, p) => o[i] = {...p});
      case DBusObjectManagerInterfacesRemovedSignal():
        final o = _tree[s.changedPath.value];
        if (o == null) return;
        s.interfaces.forEach(o.remove);
        if (o.isEmpty) _tree.remove(s.changedPath.value);
      case DBusPropertiesChangedSignal():
        final p = _tree[s.path.value]?[s.propertiesInterface];
        if (p == null) return;
        p.addAll(s.changedProperties);
        if (s.invalidatedProperties.isNotEmpty) _reread(s.path, s.propertiesInterface);
      default:
        if (!_disposed) _signals.add(s);
        return;
    }
    _changed();
  }

  Future<void> _reread(DBusObjectPath path, String interface) async {
    try {
      final p = await DBusRemoteObject(client, name: service, path: path).getAllProperties(interface);
      _tree[path.value]?[interface]?.addAll(p);
      _changed();
    } catch (_) {/* gone meanwhile */}
  }

  /// Many signals come at once (a scan): one notification for all.
  void _changed() {
    if (_notifying || _disposed) return;
    _notifying = true;
    scheduleMicrotask(() {
      _notifying = false;
      if (!_disposed) notifyListeners();
    });
  }

  Future<List<DBusValue>> call(String path, String interface, String method, [List<DBusValue> args = const [], bool interactive = false]) async =>
      (await client.callMethod(destination: service, path: DBusObjectPath(path), interface: interface, name: method, values: args, allowInteractiveAuthorization: interactive)).returnValues;

  Future<void> set(String path, String interface, String name, DBusValue value) =>
      DBusRemoteObject(client, name: service, path: DBusObjectPath(path)).setProperty(interface, name, value);

  /// Completes once [test] holds, or fails after [timeout].
  Future<void> until(bool Function() test, {Duration timeout = const Duration(seconds: 30)}) {
    if (test()) return Future.value();
    final c = Completer<void>();
    void check() {
      if (!c.isCompleted && test()) c.complete();
    }

    addListener(check);
    return c.future.timeout(timeout).whenComplete(() => removeListener(check));
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    for (final s in _subs) {
      // The connection may be gone already.
      s.cancel().catchError((Object _) {});
    }
    _signals.close();
    super.dispose();
  }
}

extension PropsRead on Props? {
  bool flag(String k) => this?[k] is DBusBoolean && this![k]!.asBoolean();
  String text(String k) => this?[k] is DBusString ? this![k]!.asString() : '';

  /// An object path; null for "/" (none).
  String? path(String k) {
    final v = this?[k];
    return v is DBusObjectPath && v.value != '/' ? v.value : null;
  }

  num? number(String k) => switch (this?[k]) {
        DBusByte(:final value) => value,
        DBusInt16(:final value) => value,
        DBusUint16(:final value) => value,
        DBusInt32(:final value) => value,
        DBusUint32(:final value) => value,
        DBusInt64(:final value) => value,
        DBusUint64(:final value) => value,
        DBusDouble(:final value) => value,
        _ => null,
      };
}
