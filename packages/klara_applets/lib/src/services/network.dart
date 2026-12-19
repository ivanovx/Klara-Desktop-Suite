import 'dart:async';
import 'dart:convert';

import 'package:dbus/dbus.dart';
import 'package:flutter/foundation.dart';

import '../applet.dart';
import 'bus.dart';

const _nm = 'org.freedesktop.NetworkManager';
const _root = '/org/freedesktop/NetworkManager';
const _device = '$_nm.Device';
const _wireless = '$_nm.Device.Wireless';
const _ap = '$_nm.AccessPoint';
const _active = '$_nm.Connection.Active';
const _saved = '$_nm.Settings.Connection';

enum WifiSecurity { open, wep, personal, enterprise }

/// One network, however many access points carry it.
@immutable
class WifiNetwork {
  const WifiNetwork({required this.ssid, required this.strength, required this.security, required this.accessPoint, this.sae = false, this.known = false, this.connected = false, this.connecting = false, this.frequency = 0});

  final String ssid;

  /// 0..1
  final double strength;
  final WifiSecurity security;

  /// The strongest one (object path).
  final String accessPoint;

  /// WPA3 only.
  final bool sae;
  final bool known;
  final bool connected;
  final bool connecting;

  /// MHz
  final int frequency;

  String get band => frequency >= 5925 ? '6 GHz' : (frequency >= 4900 ? '5 GHz' : '2.4 GHz');
}

/// NetworkManager asks for a password we do not have.
class PasswordNeeded extends AppletException {
  const PasswordNeeded([super.message = 'The password is wrong.']);
}

/// Wi-Fi (and whether a cable is in) through NetworkManager.
class NetworkService extends ChangeNotifier {
  NetworkService(DBusClient client) : _bus = BusMirror(client, _nm, root: '/org/freedesktop') {
    _bus.addListener(_onBus);
  }

  final BusMirror _bus;

  /// SSIDs of saved connections, by object path.
  final Map<String, String> _savedSsid = {};
  Set<String> _asked = {};

  bool get running => _bus.running;
  String? get device => _bus.having(_wireless).firstOrNull;
  bool get hasWifi => device != null;

  Props? get _nmProps => _bus.props(_root, _nm);
  bool get enabled => _nmProps.flag('WirelessEnabled');

  /// Not switched off by a button on the case.
  bool get hardwareOn => _nmProps?['WirelessHardwareEnabled'] is! DBusBoolean || _nmProps.flag('WirelessHardwareEnabled');

  /// 1 none, 2 portal, 3 limited, 4 full.
  int get connectivity => _nmProps.number('Connectivity')?.toInt() ?? 0;

  /// A cable (or the host of a virtual machine) is connected.
  bool get wired => _bus.tree.values.any((o) => o[_device].number('DeviceType') == 1 && o[_device].number('State') == 100);

  int get _state => _bus.props(device ?? '', _device).number('State')?.toInt() ?? 0;

  Props? get _activeConnection => _bus.props(_bus.props(device ?? '', _device).path('ActiveConnection') ?? '', _active);

  WifiNetwork? get current => networks.where((n) => n.connected || n.connecting).firstOrNull;

  /// Of the Wi-Fi connection in use.
  String? get ipAddress {
    final ip = _bus.props(_bus.props(device ?? '', _device).path('Ip4Config') ?? '', '$_nm.IP4Config')?['AddressData'];
    if (ip is! DBusArray || ip.children.isEmpty) return null;
    try {
      return ip.children.first.asStringVariantDict()['address']?.asString();
    } catch (_) {
      return null;
    }
  }

  /// In use first, then known ones, then by strength.
  List<WifiNetwork> get networks {
    final dev = device;
    if (dev == null || !enabled) return const [];
    final paths = _bus.props(dev, _wireless)?['AccessPoints'];
    if (paths is! DBusArray) return const [];
    final inUse = _bus.props(dev, _wireless).path('ActiveAccessPoint');
    final target = _activeConnection.path('SpecificObject');
    final known = _savedSsid.values.toSet();
    final best = <(String, WifiSecurity), WifiNetwork>{};
    for (final v in paths.children) {
      final path = v.asObjectPath().value;
      final p = _bus.props(path, _ap);
      final ssid = decodeSsid(p?['Ssid']);
      if (p == null || ssid.isEmpty) continue; // hidden
      final (security, sae) = _security(p);
      final old = best[(ssid, security)];
      final strength = (p.number('Strength') ?? 0) / 100;
      final here = path == inUse || (path == target && _state >= 40);
      final n = WifiNetwork(
        ssid: ssid,
        strength: here ? strength.toDouble() : (old == null || strength > old.strength ? strength.toDouble() : old.strength),
        security: security,
        accessPoint: here || old == null || (strength > old.strength && !old.connected && !old.connecting) ? path : old.accessPoint,
        sae: sae,
        known: known.contains(ssid),
        connected: (old?.connected ?? false) || (here && _state == 100),
        connecting: (old?.connecting ?? false) || (here && _state >= 40 && _state < 100),
        frequency: here || old == null ? p.number('Frequency')?.toInt() ?? 0 : old.frequency,
      );
      best[(ssid, security)] = n;
    }
    int rank(WifiNetwork n) => n.connected || n.connecting ? 0 : (n.known ? 1 : 2);
    return best.values.toList()
      ..sort((a, b) {
        final r = rank(a) - rank(b);
        if (r != 0) return r;
        final s = b.strength.compareTo(a.strength);
        return s != 0 ? s : a.ssid.compareTo(b.ssid);
      });
  }

  static String decodeSsid(DBusValue? v) {
    if (v is! DBusArray) return '';
    final bytes = v.asByteArray().toList();
    return bytes.every((b) => b == 0) ? '' : utf8.decode(bytes, allowMalformed: true);
  }

  static (WifiSecurity, bool) _security(Props p) {
    final rsn = p.number('RsnFlags')?.toInt() ?? 0;
    final both = rsn | (p.number('WpaFlags')?.toInt() ?? 0);
    const psk = 0x100, enterprise = 0x200, sae = 0x400;
    if (both & (psk | sae) != 0) return (WifiSecurity.personal, both & psk == 0);
    if (both & enterprise != 0) return (WifiSecurity.enterprise, false);
    // 0x1 = privacy without WPA; anything else in rsn is Enhanced Open.
    return ((p.number('Flags')?.toInt() ?? 0) & 1 != 0 && both == 0 ? WifiSecurity.wep : WifiSecurity.open, false);
  }

  // ── saved networks ───────────────────────────────────────────────────────

  void _onBus() {
    final paths = _bus.having(_saved).toSet();
    _savedSsid.removeWhere((p, _) => !paths.contains(p));
    for (final p in paths.difference(_asked)) {
      _readSaved(p);
    }
    _asked = paths;
    notifyListeners();
  }

  Future<Map<String, Props>> _settings(String path) async {
    final r = await _bus.call(path, _saved, 'GetSettings');
    return r.first.asDict().map((k, v) => MapEntry(k.asString(), {...v.asStringVariantDict()}));
  }

  Future<void> _readSaved(String path) async {
    try {
      final ssid = decodeSsid((await _settings(path))['802-11-wireless']?['ssid']);
      if (ssid.isEmpty || !_asked.contains(path)) return;
      _savedSsid[path] = ssid;
      notifyListeners();
    } catch (_) {/* not ours to read, or gone */}
  }

  String? _savedFor(String ssid) => _savedSsid.entries.where((e) => e.value == ssid).firstOrNull?.key;

  /// Networks the computer joins by itself.
  List<String> get savedNetworks => _savedSsid.values.toSet().toList()..sort();

  // ── actions ──────────────────────────────────────────────────────────────

  Future<void> setEnabled(bool on) => _bus.set(_root, _nm, 'WirelessEnabled', DBusBoolean(on));

  Future<void> scan() async {
    final d = device;
    if (d == null || !enabled) return;
    try {
      await _bus.call(d, _wireless, 'RequestScan', [DBusDict.stringVariant(const {})]);
    } on DBusMethodResponseException {
      // "Scanning not allowed immediately following previous scan".
    }
  }

  /// Joins [n]. Throws [PasswordNeeded] when it is secured and unknown, or
  /// when [password] is not right.
  Future<void> connect(WifiNetwork n, {String? password}) async {
    if (n.security == WifiSecurity.enterprise && !n.known) {
      throw const AppletException('This network needs a company sign-in, which Klara cannot set up yet.');
    }
    if (password == null && n.security != WifiSecurity.open && !n.known) throw const PasswordNeeded('This network needs a password.');
    final saved = _savedFor(n.ssid);
    if (saved != null) {
      if (password != null) {
        // Everything else the person set for this network stays.
        final s = await _settings(saved);
        s['802-11-wireless-security'] = {...?s['802-11-wireless-security'], ..._secret(n.security, n.sae, password)};
        await _bus.call(saved, _saved, 'Update', [_dict(s)]);
      }
      final r = await _bus.call(_root, _nm, 'ActivateConnection', [DBusObjectPath(saved), DBusObjectPath(device!), DBusObjectPath(n.accessPoint)]);
      await _wait(r.last.asObjectPath().value, secured: n.security != WifiSecurity.open);
    } else {
      await _add({
        if (password != null) '802-11-wireless-security': _secret(n.security, n.sae, password),
      }, n.accessPoint, secured: n.security != WifiSecurity.open);
    }
  }

  /// Joins a network that does not say its name.
  Future<void> connectHidden(String ssid, {String password = '', WifiSecurity security = WifiSecurity.personal}) => _add({
        'connection': {'id': DBusString(ssid), 'type': const DBusString('802-11-wireless')},
        '802-11-wireless': {'ssid': DBusArray.byte(utf8.encode(ssid)), 'hidden': const DBusBoolean(true)},
        if (password.isNotEmpty) '802-11-wireless-security': _secret(security, false, password),
      }, '/', secured: password.isNotEmpty);

  Future<void> _add(Map<String, Props> settings, String ap, {required bool secured}) async {
    final r = await _bus.call(_root, _nm, 'AddAndActivateConnection', [_dict(settings), DBusObjectPath(device!), DBusObjectPath(ap)]);
    final made = r.first.asObjectPath().value;
    try {
      await _wait(r.last.asObjectPath().value, secured: secured);
    } catch (_) {
      // A network that never worked is not a known one.
      await _delete(made).catchError((Object _) {});
      rethrow;
    }
  }

  static Props _secret(WifiSecurity s, bool sae, String password) => s == WifiSecurity.wep
      ? {'key-mgmt': const DBusString('none'), 'wep-key0': DBusString(password)}
      : {'key-mgmt': DBusString(sae ? 'sae' : 'wpa-psk'), 'psk': DBusString(password)};

  static DBusValue _dict(Map<String, Props> s) => DBusDict(DBusSignature('s'), DBusSignature('a{sv}'), {
        for (final e in s.entries) DBusString(e.key): DBusDict.stringVariant(e.value),
      });

  /// Until the connection is up; its failure in words.
  Future<void> _wait(String active, {required bool secured}) async {
    final dev = device!;
    int? reason;
    // The reason is told once, in the signal, and then replaced by the next.
    final sub = _bus.signals.listen((s) {
      if (s.path.value == dev && s.name == 'StateChanged' && s.interface == _device && s.values.length == 3) {
        final (now, why) = (s.values[0].asUint32(), s.values[2].asUint32());
        if (now == 120 || (now == 60 && why != 0)) reason = why;
      }
    });
    try {
      var seen = false;
      await _bus.until(() {
        final p = _bus.props(active, _active);
        seen |= p != null;
        final s = p.number('State');
        return s == 2 || s == 4 || (seen && p == null) || reason != null;
      }, timeout: const Duration(seconds: 45));
      if (reason == null && _bus.props(active, _active).number('State') == 2) return;
      // no secrets, supplicant disconnect / config / failed / timeout
      if (secured && const {7, 8, 9, 10, 11}.contains(reason)) {
        await disconnect().catchError((Object _) {});
        throw const PasswordNeeded();
      }
      throw AppletException(switch (reason) {
        5 || 15 || 16 || 17 => 'The network did not give an address.',
        53 => 'The network is out of range.',
        _ => 'Could not join the network.',
      });
    } on TimeoutException {
      throw const AppletException('The network did not answer.');
    } finally {
      await sub.cancel();
    }
  }

  Future<void> disconnect() async {
    final d = device;
    if (d != null) await _bus.call(d, _device, 'Disconnect');
  }

  Future<void> forget(String ssid) async {
    for (final e in _savedSsid.entries.where((e) => e.value == ssid).toList()) {
      await _delete(e.key);
    }
  }

  /// Done when it is gone here too, so the next try does not use it.
  Future<void> _delete(String path) async {
    await _bus.call(path, _saved, 'Delete');
    await _bus.until(() => _bus.props(path, _saved) == null, timeout: const Duration(seconds: 2));
    _savedSsid.remove(path);
  }

  @override
  void dispose() {
    _bus
      ..removeListener(_onBus)
      ..dispose();
    super.dispose();
  }
}
