import 'package:dbus/dbus.dart';
import 'package:flutter/foundation.dart';

import 'bus_object.dart';

/// `org.freedesktop.ScreenSaver`: a film or a call keeps the screen from
/// locking by itself; programs can lock it and learn that it is locked.
/// Nobody can unlock it from here.
class ScreenSaverService extends ChangeNotifier {
  ScreenSaverService({required this.lock, this.onActivity});

  static const busName = 'org.freedesktop.ScreenSaver';

  final VoidCallback lock;

  /// As if the user had touched something.
  final VoidCallback? onActivity;

  final Map<int, ({String? sender, String app, String reason})> _inhibitors = {};
  int _last = 0;
  bool _active = false;
  DateTime _since = DateTime.now();

  /// Somebody needs the screen.
  bool get inhibited => _inhibitors.isNotEmpty;

  /// Who, and why.
  Iterable<(String, String)> get inhibitors => _inhibitors.values.map((i) => (i.app, i.reason));

  /// The lock screen is up.
  bool get active => _active;
  set active(bool v) {
    if (v == _active) return;
    _active = v;
    _since = DateTime.now();
    for (final o in objects) {
      o.emit('ActiveChanged', [DBusBoolean(v)]);
    }
  }

  /// The program behind [sender] ended, maybe without a word.
  void gone(String sender) {
    final before = _inhibitors.length;
    _inhibitors.removeWhere((_, i) => i.sender == sender);
    if (_inhibitors.length != before) notifyListeners();
  }

  /// Programs use either path.
  late final List<BusObject> objects = [for (final p in const ['/org/freedesktop/ScreenSaver', '/ScreenSaver']) _object(p)];

  BusObject _object(String path) => BusObject(path, busName, signals: const {'ActiveChanged': 'b'}, methods: {
        'Inhibit': BusMethod('ss', 'u', (c) {
          _inhibitors[++_last] = (sender: c.sender, app: c.values[0].asString(), reason: c.values[1].asString());
          notifyListeners();
          return [DBusUint32(_last)];
        }),
        'UnInhibit': BusMethod('u', '', (c) {
          final cookie = c.values[0].asUint32();
          if (_inhibitors[cookie]?.sender == c.sender && _inhibitors.remove(cookie) != null) notifyListeners();
          return const [];
        }),
        'Lock': BusMethod('', '', (_) {
          lock();
          return const [];
        }),
        'SetActive': BusMethod('b', 'b', (c) {
          final on = c.values[0].asBoolean();
          if (on) lock();
          return [DBusBoolean(on)];
        }),
        'GetActive': BusMethod('', 'b', (_) => [DBusBoolean(_active)]),
        'GetActiveTime': BusMethod('', 'u', (_) => [DBusUint32(_active ? DateTime.now().difference(_since).inSeconds : 0)]),
        'SimulateUserActivity': BusMethod('', '', (_) {
          onActivity?.call();
          return const [];
        }),
      });
}
