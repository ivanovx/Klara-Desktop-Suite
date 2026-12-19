import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dbus/dbus.dart';
import 'package:flutter/foundation.dart';

import '../applet.dart';
import 'bus.dart';

const _bluez = 'org.bluez';
const _adapter = 'org.bluez.Adapter1';
const _dev = 'org.bluez.Device1';

@immutable
class BluetoothDevice {
  const BluetoothDevice({required this.path, required this.name, required this.kind, required this.paired, required this.connected, this.battery});

  final String path;
  final String name;

  /// BlueZ's icon name: audio-headset, input-keyboard, phone …
  final String kind;
  final bool paired;
  final bool connected;

  /// 0..1
  final double? battery;
}

enum PairingKind { confirm, enterPin, showCode, allow }

/// Something a device being paired wants from the person.
class PairingQuestion {
  PairingQuestion(this.kind, this.device, {this.code});

  final PairingKind kind;
  final String device;
  final String? code;
  final Completer<String?> _answer = Completer();

  /// The PIN for [PairingKind.enterPin], anything for yes, null for no.
  void answer(String? a) {
    if (!_answer.isCompleted) _answer.complete(a);
  }
}

/// Bluetooth through BlueZ.
class BluetoothService extends ChangeNotifier {
  BluetoothService(this._client) : _bus = BusMirror(_client, _bluez) {
    _bus.addListener(_onBus);
  }

  final DBusClient _client;
  final BusMirror _bus;
  _Agent? _agent;
  bool _agentKnown = false;
  bool _scanning = false;

  PairingQuestion? _question;
  PairingQuestion? get question => _question;

  /// A question came up, perhaps with no panel open.
  VoidCallback? onQuestion;

  String? get _path => _bus.having(_adapter).firstOrNull;
  bool get hasAdapter => _path != null;
  bool get enabled => _bus.props(_path ?? '', _adapter).flag('Powered');
  bool get discovering => _bus.props(_path ?? '', _adapter).flag('Discovering');
  bool get discoverable => _bus.props(_path ?? '', _adapter).flag('Discoverable');
  String get name => _bus.props(_path ?? '', _adapter).text('Alias');

  /// Connected, then paired, then whatever is nearby and has a name.
  List<BluetoothDevice> get devices {
    final list = <BluetoothDevice>[];
    for (final path in _bus.having(_dev)) {
      final p = _bus.props(path, _dev);
      if (p.path('Adapter') case final a? when a != _path) continue;
      final paired = p.flag('Paired');
      if (!paired && p.text('Name').isEmpty) continue;
      final charge = _bus.props(path, 'org.bluez.Battery1').number('Percentage');
      list.add(BluetoothDevice(
        path: path,
        name: p.text('Alias').isNotEmpty ? p.text('Alias') : p.text('Name'),
        kind: p.text('Icon'),
        paired: paired,
        connected: p.flag('Connected'),
        battery: charge == null ? null : charge / 100,
      ));
    }
    int rank(BluetoothDevice d) => d.connected ? 0 : (d.paired ? 1 : 2);
    return list
      ..sort((a, b) {
        final r = rank(a) - rank(b);
        return r != 0 ? r : a.name.toLowerCase().compareTo(b.name.toLowerCase());
      });
  }

  void _onBus() {
    if (!_bus.running) {
      _agentKnown = false;
      _scanning = false;
      _ask(null);
    } else if (!_agentKnown) {
      _agentKnown = true;
      _register();
    }
    notifyListeners();
  }

  Future<void> _register() async {
    try {
      if (_agent == null) {
        _agent = _Agent(this);
        await _client.registerObject(_agent!);
      }
      await _bus.call('/org/bluez', 'org.bluez.AgentManager1', 'RegisterAgent', [_agent!.path, const DBusString('KeyboardDisplay')]);
      await _bus.call('/org/bluez', 'org.bluez.AgentManager1', 'RequestDefaultAgent', [_agent!.path]);
    } catch (e) {
      debugPrint('[Bluetooth] agent: $e');
    }
  }

  void _ask(PairingQuestion? q) {
    if (_question == q) return;
    _question?.answer(null);
    _question = q;
    notifyListeners();
    if (q != null) onQuestion?.call();
  }

  Future<String?> _put(PairingKind kind, DBusValue device, {String? code}) {
    final q = PairingQuestion(kind, _nameOf(device), code: code);
    _ask(q);
    return q._answer.future.whenComplete(() {
      if (_question == q) _ask(null);
    });
  }

  String _nameOf(DBusValue device) {
    final p = _bus.props(device.asObjectPath().value, _dev);
    return p.text('Alias').isNotEmpty ? p.text('Alias') : 'A device';
  }

  // ── actions ──────────────────────────────────────────────────────────────

  Future<void> setEnabled(bool on) async {
    Future<void> set() => _bus.set(_path!, _adapter, 'Powered', DBusBoolean(on));
    try {
      await set();
    } on DBusMethodResponseException {
      // Blocked by rfkill ("airplane mode"): lift that, if we may.
      if (!on || !await _unblock()) rethrow;
      await Future<void>.delayed(const Duration(milliseconds: 500));
      await set();
    }
  }

  static Future<bool> _unblock() async {
    try {
      // struct rfkill_event: u32 idx, u8 type (2 = bluetooth), u8 op
      // (3 = change all), u8 soft, u8 hard
      final f = await File('/dev/rfkill').open(mode: FileMode.writeOnlyAppend);
      await f.writeFrom(Uint8List.fromList([0, 0, 0, 0, 2, 3, 0, 0]));
      await f.close();
      return true;
    } on FileSystemException {
      return false;
    }
  }

  Future<void> setDiscoverable(bool on) => _bus.set(_path!, _adapter, 'Discoverable', DBusBoolean(on));

  Future<void> startScan() async {
    if (_scanning || !enabled) return;
    _scanning = true;
    try {
      await _bus.call(_path!, _adapter, 'StartDiscovery');
    } catch (e) {
      _scanning = false;
      debugPrint('[Bluetooth] scan: $e');
    }
  }

  Future<void> stopScan() async {
    if (!_scanning) return;
    _scanning = false;
    try {
      await _bus.call(_path!, _adapter, 'StopDiscovery');
    } catch (_) {/* stopped already */}
  }

  Future<void> connect(BluetoothDevice d) async {
    try {
      if (!d.paired) {
        await _bus.call(d.path, _dev, 'Pair');
        await _bus.set(d.path, _dev, 'Trusted', const DBusBoolean(true));
      }
      await _bus.call(d.path, _dev, 'Connect');
    } on DBusMethodResponseException catch (e) {
      throw AppletException(switch (e.errorName.split('.').last) {
        'AuthenticationFailed' || 'AuthenticationRejected' => '“${d.name}” did not accept the pairing.',
        'AuthenticationCanceled' => 'Pairing was cancelled.',
        'AuthenticationTimeout' || 'ConnectionAttemptFailed' => '“${d.name}” does not answer. Is it on and nearby?',
        _ => 'Could not connect to “${d.name}”.',
      });
    }
  }

  Future<void> disconnect(BluetoothDevice d) => _bus.call(d.path, _dev, 'Disconnect');

  Future<void> forget(BluetoothDevice d) => _bus.call(_path!, _adapter, 'RemoveDevice', [DBusObjectPath(d.path)]);

  @override
  void dispose() {
    _question?.answer(null);
    _bus
      ..removeListener(_onBus)
      ..dispose();
    super.dispose();
  }
}

/// `org.bluez.Agent1`: BlueZ asks us, we ask the person.
class _Agent extends DBusObject {
  _Agent(this.service) : super(DBusObjectPath('/org/klara/bluetooth/agent'));

  final BluetoothService service;

  static final _rejected = DBusMethodErrorResponse('org.bluez.Error.Rejected', const [DBusString('Rejected')]);

  @override
  Future<DBusMethodResponse> handleMethodCall(DBusMethodCall call) async {
    if (call.interface != 'org.bluez.Agent1') return DBusMethodErrorResponse.unknownInterface();
    final v = call.values;
    DBusMethodResponse ok([List<DBusValue> r = const []]) => DBusMethodSuccessResponse(r);
    switch (call.name) {
      case 'Release':
        return ok();
      case 'Cancel':
        service._ask(null);
        return ok();
      case 'RequestPinCode':
        final pin = await service._put(PairingKind.enterPin, v[0]);
        return pin == null || pin.isEmpty ? _rejected : ok([DBusString(pin)]);
      case 'RequestPasskey':
        final n = int.tryParse(await service._put(PairingKind.enterPin, v[0]) ?? '');
        return n == null ? _rejected : ok([DBusUint32(n)]);
      case 'DisplayPinCode':
        unawaited(service._put(PairingKind.showCode, v[0], code: v[1].asString()));
        return ok();
      case 'DisplayPasskey':
        final code = v[1].asUint32().toString().padLeft(6, '0');
        // Called again for every digit typed.
        if (service._question?.code != code) unawaited(service._put(PairingKind.showCode, v[0], code: code));
        return ok();
      case 'RequestConfirmation':
        return await service._put(PairingKind.confirm, v[0], code: v[1].asUint32().toString().padLeft(6, '0')) == null ? _rejected : ok();
      case 'RequestAuthorization':
        return await service._put(PairingKind.allow, v[0]) == null ? _rejected : ok();
      case 'AuthorizeService':
        if (service._bus.props(v[0].asObjectPath().value, _dev).flag('Paired')) return ok();
        return await service._put(PairingKind.allow, v[0]) == null ? _rejected : ok();
    }
    return DBusMethodErrorResponse.unknownMethod();
  }
}
