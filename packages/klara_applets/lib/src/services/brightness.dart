import 'dart:async';
import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:flutter/foundation.dart';

/// The built-in screen's backlight. Read from sysfs; set through logind,
/// which lets the person at the screen do it without being root.
class BrightnessService extends ChangeNotifier {
  BrightnessService(this._client, {String sysfs = '/sys/class/backlight', this.poll = const Duration(seconds: 2)}) : _root = Directory(sysfs) {
    _find();
    // sysfs does not tell about changes made by others (firmware keys).
    if (_dir != null) _timer = Timer.periodic(poll, (_) => _read());
  }

  final DBusClient _client;
  final Directory _root;
  final Duration poll;
  Timer? _timer;
  Directory? _dir;
  int _max = 1;
  int _now = 0;
  int? _wanted;
  bool _sending = false;

  bool get available => _dir != null;

  /// 0..1
  double get level => _now / _max;

  void _find() {
    // The firmware's interface is the right one when a laptop has several.
    int rank(Directory d) => switch (_text(d, 'type')) { 'firmware' => 0, 'platform' => 1, _ => 2 };
    try {
      final all = [for (final e in _root.listSync()) Directory(e.path)]..sort((a, b) => rank(a) - rank(b));
      for (final d in all) {
        final max = int.tryParse(_text(d, 'max_brightness')) ?? 0;
        if (max <= 0) continue;
        _dir = d;
        _max = max;
        _read();
        return;
      }
    } on FileSystemException {
      // No backlight on this computer.
    }
  }

  static String _text(Directory d, String name) {
    try {
      return File('${d.path}/$name').readAsStringSync().trim();
    } on FileSystemException {
      return '';
    }
  }

  void _read() {
    if (_sending) return;
    final n = int.tryParse(_text(_dir!, 'brightness'));
    if (n == null || n == _now) return;
    _now = n;
    notifyListeners();
  }

  /// Never quite 0: the screen would go dark for good on some panels.
  Future<void> setLevel(double v) async {
    if (_dir == null) return;
    final least = (_max / 100).ceil();
    _now = (v.clamp(0.0, 1.0) * _max).round().clamp(least, _max);
    _wanted = _now;
    notifyListeners();
    if (_sending) return;
    // A slider moves faster than the bus: send the latest, skip the rest.
    _sending = true;
    try {
      while (_wanted != null) {
        final n = _wanted!;
        _wanted = null;
        await _client.callMethod(
          destination: 'org.freedesktop.login1',
          path: DBusObjectPath('/org/freedesktop/login1/session/auto'),
          interface: 'org.freedesktop.login1.Session',
          name: 'SetBrightness',
          values: [const DBusString('backlight'), DBusString(_dir!.path.split('/').last), DBusUint32(n)],
        );
      }
    } finally {
      _wanted = null;
      _sending = false;
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}
