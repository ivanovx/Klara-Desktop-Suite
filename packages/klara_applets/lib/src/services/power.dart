import 'dart:async';
import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:flutter/foundation.dart';

import 'bus.dart';

const _display = '/org/freedesktop/UPower/devices/DisplayDevice';
const _upDevice = 'org.freedesktop.UPower.Device';

/// Battery from UPower, or straight from the kernel where UPower is not
/// installed, and the energy mode from power-profiles-daemon.
class PowerService extends ChangeNotifier {
  PowerService(DBusClient client, {String sysfs = '/sys/class/power_supply', Duration poll = const Duration(seconds: 30)})
      : _sys = Directory(sysfs),
        _up = BusMirror(client, 'org.freedesktop.UPower', root: '/org/freedesktop/UPower', objects: const {
          _display: [_upDevice],
          '/org/freedesktop/UPower': ['org.freedesktop.UPower'],
        }),
        _profiles = BusMirror(client, 'net.hadess.PowerProfiles', root: '/net/hadess/PowerProfiles', objects: const {
          '/net/hadess/PowerProfiles': ['net.hadess.PowerProfiles'],
        }) {
    _up.addListener(notifyListeners);
    _profiles.addListener(notifyListeners);
    _readSys();
    _timer = Timer.periodic(poll, (_) => _readSys());
  }

  final Directory _sys;
  final BusMirror _up;
  final BusMirror _profiles;
  late final Timer _timer;

  double? _sysLevel;
  String _sysStatus = '';
  Duration? _sysLeft;
  bool _sysPlugged = false;

  Props? get _d => _up.props(_display, _upDevice);
  bool get _upower => _d != null && _d.flag('IsPresent');

  bool get hasBattery => _upower || _sysLevel != null;

  /// 0..1
  double get level => _upower ? (_d.number('Percentage') ?? 0) / 100 : _sysLevel ?? 0;

  /// 1 charging, 2 discharging, 4 full, 5 pending
  bool get charging => _upower ? _d.number('State') == 1 : _sysStatus == 'Charging';
  bool get full => _upower ? _d.number('State') == 4 : _sysStatus == 'Full';
  bool get pluggedIn => _upower ? !_up.props('/org/freedesktop/UPower', 'org.freedesktop.UPower').flag('OnBattery') : _sysPlugged;

  /// Until empty or full; null while it is not known.
  Duration? get left {
    if (!_upower) return _sysLeft;
    final s = _d.number(charging ? 'TimeToFull' : 'TimeToEmpty')?.toInt() ?? 0;
    return s <= 0 ? null : Duration(seconds: s);
  }

  // ── energy mode ──────────────────────────────────────────────────────────

  Props? get _p => _profiles.props('/net/hadess/PowerProfiles', 'net.hadess.PowerProfiles');
  String? get profile => _p == null ? null : _p.text('ActiveProfile');

  /// power-saver, balanced, performance: the ones this computer has.
  List<String> get profiles {
    final v = _p?['Profiles'];
    if (v is! DBusArray) return const [];
    return [for (final x in v.children) x.asStringVariantDict()['Profile']?.asString() ?? ''];
  }

  Future<void> setProfile(String p) => _profiles.set('/net/hadess/PowerProfiles', 'net.hadess.PowerProfiles', 'ActiveProfile', DBusString(p));

  // ── /sys ─────────────────────────────────────────────────────────────────

  void _readSys() {
    if (_upower) return;
    double? level;
    var status = '';
    Duration? left;
    var plugged = false;
    try {
      for (final e in _sys.listSync()) {
        String text(String n) {
          try {
            return File('${e.path}/$n').readAsStringSync().trim();
          } on FileSystemException {
            return '';
          }
        }

        if (text('type') != 'Battery') {
          plugged |= text('online') == '1';
        } else if (text('scope') != 'Device' && level == null) {
          // A mouse has a battery too, with scope "Device".
          final pct = int.tryParse(text('capacity'));
          if (pct == null) continue;
          level = (pct / 100).clamp(0.0, 1.0);
          status = text('status');
          double n(String a, String b) => double.tryParse(text(a)) ?? double.tryParse(text(b)) ?? 0;
          final now = n('energy_now', 'charge_now'), full = n('energy_full', 'charge_full');
          final rate = n('power_now', 'current_now').abs();
          final amount = status == 'Charging' ? full - now : now;
          if (rate > 0 && amount > 0 && (status == 'Charging' || status == 'Discharging')) {
            left = Duration(minutes: (amount / rate * 60).round());
          }
        }
      }
    } on FileSystemException {
      // No such directory: no battery.
    }
    if (level == _sysLevel && status == _sysStatus && left == _sysLeft && plugged == _sysPlugged) return;
    _sysLevel = level;
    _sysStatus = status;
    _sysLeft = left;
    _sysPlugged = plugged;
    notifyListeners();
  }

  @override
  void dispose() {
    _timer.cancel();
    _up.dispose();
    _profiles.dispose();
    super.dispose();
  }
}
