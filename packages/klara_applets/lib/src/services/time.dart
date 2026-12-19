import 'dart:async';
import 'dart:ffi';

import 'package:dbus/dbus.dart';
import 'package:flutter/foundation.dart';

import 'bus.dart';

const _td = 'org.freedesktop.timedate1';
const _path = '/org/freedesktop/timedate1';

/// The time, ticking, and the system's clock settings (systemd-timedated).
class TimeService extends ChangeNotifier {
  TimeService(DBusClient client, {DateTime Function()? now})
      : _clock = now ?? DateTime.now,
        _bus = BusMirror(client, _td, root: _path, onDemand: true, objects: const {
          _path: [_td],
        }) {
    _bus.addListener(_onBus);
    _schedule();
  }

  final DateTime Function() _clock;
  final BusMirror _bus;
  Timer? _timer;
  bool _seconds = false;

  DateTime get now => _clock();

  /// Tick every second instead of every minute.
  set seconds(bool v) {
    if (_seconds == v) return;
    _seconds = v;
    _schedule();
  }

  void _schedule() {
    _timer?.cancel();
    final t = _clock();
    final next = _seconds ? 1000 - t.millisecond : 60000 - t.second * 1000 - t.millisecond;
    _timer = Timer(Duration(milliseconds: next + 2), () {
      notifyListeners();
      _schedule();
    });
  }

  // ── system clock ─────────────────────────────────────────────────────────

  String? _zone;
  bool get canSet => _bus.running;
  String get zone => _bus.props(_path, _td).text('Timezone');
  bool get automatic => _bus.props(_path, _td).flag('NTP');
  bool get canAutomatic => _bus.props(_path, _td).flag('CanNTP');

  void _onBus() {
    final z = zone;
    if (_zone != null && z.isNotEmpty && z != _zone) _rereadZone();
    if (z.isNotEmpty) _zone = z;
    _schedule(); // the clock may have jumped
    notifyListeners();
  }

  /// The C library keeps the zone it found at start.
  static void _rereadZone() {
    try {
      DynamicLibrary.process().lookupFunction<Void Function(), void Function()>('tzset')();
    } on ArgumentError {
      // Not there: right again after logging in.
    }
  }

  Future<List<String>> zones() async => (await _bus.call(_path, _td, 'ListTimezones')).first.asStringArray().toList();

  // timedated says nothing about NTP changing, so ask again afterwards.
  Future<void> setZone(String z) async {
    await _bus.call(_path, _td, 'SetTimezone', [DBusString(z), const DBusBoolean(true)], true);
    await _bus.refresh();
  }

  Future<void> setAutomatic(bool on) async {
    await _bus.call(_path, _td, 'SetNTP', [DBusBoolean(on), const DBusBoolean(true)], true);
    await _bus.refresh();
  }

  Future<void> setTime(DateTime t) async {
    await _bus.call(_path, _td, 'SetTime', [DBusInt64(t.microsecondsSinceEpoch), const DBusBoolean(false), const DBusBoolean(true)], true);
    await _bus.refresh();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _bus.dispose();
    super.dispose();
  }
}
