/// Fake system services on a private bus. Plain Dart: works without Flutter.
library;

import 'dart:convert';
import 'dart:io';

import 'package:dbus/dbus.dart';

/// An object whose properties tests set and whose methods they script.
class FakeObject extends DBusObject {
  FakeObject(String path, this.props, {this.onCall, super.isObjectManager}) : super(DBusObjectPath(path));

  final Map<String, Map<String, DBusValue>> props;

  /// Null: the call succeeds with nothing.
  Future<DBusMethodResponse>? Function(DBusMethodCall call)? onCall;
  final List<DBusMethodCall> calls = [];

  @override
  Map<String, Map<String, DBusValue>> get interfacesAndProperties => props;

  Future<void> change(String interface, Map<String, DBusValue> values) async {
    (props[interface] ??= {}).addAll(values);
    await emitPropertiesChanged(interface, changedProperties: values);
  }

  @override
  Future<DBusMethodResponse> handleMethodCall(DBusMethodCall call) async {
    calls.add(call);
    return await onCall?.call(call) ?? DBusMethodSuccessResponse();
  }

  @override
  Future<DBusMethodResponse> getProperty(String interface, String name) async {
    final v = props[interface]?[name];
    return v == null ? DBusMethodErrorResponse.unknownProperty() : DBusGetPropertyResponse(v);
  }

  @override
  Future<DBusMethodResponse> setProperty(String interface, String name, DBusValue value) async {
    await change(interface, {name: value});
    return DBusMethodSuccessResponse();
  }

  @override
  Future<DBusMethodResponse> getAllProperties(String interface) async => DBusGetAllPropertiesResponse(props[interface] ?? const {});
}

/// A private system bus with a laptop's services on it.
class FakeSystem {
  FakeSystem._(this._server, this.address);

  final DBusServer _server;
  final DBusAddress address;
  final List<DBusClient> _clients = [];

  static Future<FakeSystem> start(Directory dir) async {
    final server = DBusServer();
    final address = await server.listenAddress(DBusAddress.unix(path: '${dir.path}/system-bus'));
    return FakeSystem._(server, address);
  }

  DBusClient client() {
    final c = DBusClient(address);
    _clients.add(c);
    return c;
  }

  Future<DBusClient> service(String name, List<FakeObject> objects) async {
    final c = client();
    for (final o in objects) {
      await c.registerObject(o);
    }
    await c.requestName(name);
    return c;
  }

  Future<void> close() async {
    for (final c in _clients) {
      await c.close();
    }
    await _server.close();
  }
}

/// NetworkManager with one Wi-Fi card. The password of every network is
/// "right password".
class FakeNetworkManager {
  static const nm = 'org.freedesktop.NetworkManager', root = '/org/freedesktop/NetworkManager';
  static const _dev = '$root/Devices/1';

  late final DBusClient client;
  late final FakeObject manager;
  late final FakeObject device;
  final Map<String, FakeObject> saved = {};
  int _n = 0;

  /// (ssid, strength, RSN flags)
  Future<void> start(FakeSystem system, {List<(String, int, int)> networks = const [], List<String> known = const [], String? connected}) async {
    final aps = [
      for (final (i, (ssid, strength, rsn)) in networks.indexed)
        FakeObject('$root/AccessPoint/$i', {
          '$nm.AccessPoint': {
            'Ssid': DBusArray.byte(utf8.encode(ssid)),
            'Strength': DBusByte(strength),
            'Flags': DBusUint32(rsn == 0 ? 0 : 1),
            'WpaFlags': const DBusUint32(0),
            'RsnFlags': DBusUint32(rsn),
            'Frequency': DBusUint32(i.isEven ? 5180 : 2412),
          },
        }),
    ];
    final at = connected == null ? -1 : networks.indexWhere((n) => n.$1 == connected);
    device = FakeObject(_dev, {
      '$nm.Device': {'DeviceType': const DBusUint32(2), 'State': DBusUint32(at < 0 ? 30 : 100), 'ActiveConnection': DBusObjectPath('/'), 'Ip4Config': DBusObjectPath('$root/IP4Config/1')},
      '$nm.Device.Wireless': {'AccessPoints': DBusArray.objectPath([for (final a in aps) a.path]), 'ActiveAccessPoint': DBusObjectPath(at < 0 ? '/' : aps[at].path.value)},
    }, onCall: (c) {
      if (c.name == 'Disconnect') {
        return () async {
          await device.change('$nm.Device.Wireless', {'ActiveAccessPoint': DBusObjectPath('/')});
          await device.change('$nm.Device', {'State': const DBusUint32(30)});
          return DBusMethodSuccessResponse();
        }();
      }
      return null;
    });
    manager = FakeObject(root, {
      nm: {'WirelessEnabled': const DBusBoolean(true), 'WirelessHardwareEnabled': const DBusBoolean(true), 'Connectivity': const DBusUint32(4)},
    }, onCall: (c) => switch (c.name) {
          'AddAndActivateConnection' => _add(c, aps),
          'ActivateConnection' => _activate(saved[c.values[0].asObjectPath().value]!, c.values[2].asObjectPath().value, const DBusString('right password')),
          _ => null,
        });
    client = await system.service(nm, [
      FakeObject('/org/freedesktop', {}, isObjectManager: true),
      manager,
      device,
      FakeObject('$root/IP4Config/1', {
        '$nm.IP4Config': {
          'AddressData': DBusArray(DBusSignature('a{sv}'), [DBusDict.stringVariant({'address': const DBusString('192.168.1.20'), 'prefix': const DBusUint32(24)})]),
        },
      }),
      ...aps,
      for (final k in known) _save(k),
    ]);
  }

  FakeObject _save(String ssid) {
    late final FakeObject o;
    var settings = DBusDict(DBusSignature('s'), DBusSignature('a{sv}'), {
      const DBusString('802-11-wireless'): DBusDict.stringVariant({'ssid': DBusArray.byte(utf8.encode(ssid))}),
      const DBusString('ipv4'): DBusDict.stringVariant({'method': const DBusString('manual')}),
    });
    o = FakeObject('$root/Settings/${_n++}', {
      '$nm.Settings.Connection': {'Unsaved': const DBusBoolean(false)},
    }, onCall: (c) => switch (c.name) {
          'GetSettings' => Future.value(DBusMethodSuccessResponse([settings])),
          'Update' => () async {
              settings = c.values.first as DBusDict;
              return DBusMethodSuccessResponse();
            }(),
          'Delete' => () async {
              saved.remove(o.path.value);
              await client.unregisterObject(o);
              return DBusMethodSuccessResponse();
            }(),
          _ => null,
        });
    return saved[o.path.value] = o;
  }

  Future<DBusMethodResponse> _add(DBusMethodCall c, List<FakeObject> aps) async {
    final s = c.values[0].asDict().map((k, v) => MapEntry(k.asString(), v.asStringVariantDict()));
    final ap = c.values[2].asObjectPath().value;
    final ssid = s['802-11-wireless']?['ssid'] ?? aps.firstWhere((a) => a.path.value == ap).props['$nm.AccessPoint']!['Ssid']!;
    final o = _save(utf8.decode(ssid.asByteArray().toList()));
    await client.registerObject(o);
    final r = await _activate(o, ap, s['802-11-wireless-security']?['psk']) as DBusMethodSuccessResponse;
    return DBusMethodSuccessResponse([o.path, ...r.values]);
  }

  Future<DBusMethodResponse> _activate(FakeObject conn, String ap, DBusValue? psk) async {
    final active = FakeObject('$root/ActiveConnection/${_n++}', {
      '$nm.Connection.Active': {'State': const DBusUint32(1), 'SpecificObject': DBusObjectPath(ap), 'Connection': conn.path},
    });
    await client.registerObject(active);
    await device.change('$nm.Device', {'State': const DBusUint32(50), 'ActiveConnection': active.path});
    Future<void>.delayed(const Duration(milliseconds: 20), () async {
      if (psk == null || psk.asString() == 'right password') {
        await device.change('$nm.Device', {'State': const DBusUint32(100)});
        await device.change('$nm.Device.Wireless', {'ActiveAccessPoint': DBusObjectPath(ap)});
        await active.change('$nm.Connection.Active', {'State': const DBusUint32(2)});
      } else {
        await device.emitSignal('$nm.Device', 'StateChanged', const [DBusUint32(60), DBusUint32(50), DBusUint32(8)]);
        await device.change('$nm.Device', {'State': const DBusUint32(60)});
      }
    });
    return DBusMethodSuccessResponse([active.path]);
  }
}

/// BlueZ with an adapter. Pairing asks to confirm 123456.
class FakeBluez {
  late final DBusClient client;
  late final FakeObject adapter;
  final Map<String, FakeObject> devices = {};
  String? _agentOwner;
  DBusObjectPath? _agent;

  Future<void> start(FakeSystem system, {bool powered = true, List<(String name, String icon, bool paired, bool connected, int? battery)> nearby = const []}) async {
    adapter = FakeObject('/org/bluez/hci0', {
      'org.bluez.Adapter1': {'Powered': DBusBoolean(powered), 'Discovering': const DBusBoolean(false), 'Alias': const DBusString('klara')},
    }, onCall: (c) => switch (c.name) {
          'StartDiscovery' || 'StopDiscovery' => () async {
              await adapter.change('org.bluez.Adapter1', {'Discovering': DBusBoolean(c.name == 'StartDiscovery')});
              return DBusMethodSuccessResponse();
            }(),
          'RemoveDevice' => () async {
              await client.unregisterObject(devices.values.firstWhere((d) => d.path == c.values.first));
              return DBusMethodSuccessResponse();
            }(),
          _ => null,
        });
    for (final (i, (name, icon, paired, connected, battery)) in nearby.indexed) {
      late final FakeObject d;
      d = FakeObject('/org/bluez/hci0/dev_$i', {
        'org.bluez.Device1': {
          'Name': DBusString(name), 'Alias': DBusString(name), 'Icon': DBusString(icon), 'Paired': DBusBoolean(paired), 'Connected': DBusBoolean(connected), 'Adapter': DBusObjectPath('/org/bluez/hci0'), //
        },
        if (battery != null) 'org.bluez.Battery1': {'Percentage': DBusByte(battery)},
      }, onCall: (c) => switch (c.name) {
            'Connect' || 'Disconnect' => () async {
                await d.change('org.bluez.Device1', {'Connected': DBusBoolean(c.name == 'Connect')});
                return DBusMethodSuccessResponse();
              }(),
            'Pair' => () async {
                try {
                  await client.callMethod(destination: _agentOwner, path: _agent!, interface: 'org.bluez.Agent1', name: 'RequestConfirmation', values: [d.path, const DBusUint32(123456)]);
                } on DBusMethodResponseException {
                  return DBusMethodErrorResponse('org.bluez.Error.AuthenticationCanceled');
                }
                await d.change('org.bluez.Device1', {'Paired': const DBusBoolean(true)});
                return DBusMethodSuccessResponse();
              }(),
            _ => null,
          });
      devices[name] = d;
    }
    client = await system.service('org.bluez', [
      FakeObject('/', {}, isObjectManager: true),
      FakeObject('/org/bluez', {'org.bluez.AgentManager1': {}}, onCall: (c) {
        if (c.name == 'RegisterAgent') {
          _agentOwner = c.sender;
          _agent = c.values.first.asObjectPath();
        }
        return null;
      }),
      adapter,
      ...devices.values,
    ]);
  }
}
