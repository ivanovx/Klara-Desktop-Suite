import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:klara_applets/klara_applets.dart';
import 'package:klara_applets/testing.dart';

Future<void> until(bool Function() test) async {
  for (var i = 0; i < 400 && !test(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(test(), isTrue);
}

void main() {
  late Directory dir;
  late FakeSystem system;
  setUp(() async {
    dir = Directory.systemTemp.createTempSync('klara_applets_');
    system = await FakeSystem.start(dir);
  });
  tearDown(() async {
    await system.close();
    dir.deleteSync(recursive: true);
  });

  group('wi-fi', () {
    late FakeNetworkManager nm;
    late NetworkService net;
    Future<void> start({List<String> known = const [], String? connected}) async {
      nm = FakeNetworkManager();
      await nm.start(system, networks: [('Home', 50, 0x100), ('Home', 80, 0x100), ('Cafe', 90, 0), ('New', 70, 0x400), ('Office', 60, 0x200)], known: known, connected: connected);
      net = NetworkService(system.client());
      addTearDown(net.dispose);
      await until(() => net.hasWifi && net.savedNetworks.length == known.length);
    }

    WifiNetwork by(String s) => net.networks.firstWhere((n) => n.ssid == s);

    test('lists each network once, the one in use and known ones first', () async {
      await start(known: ['New'], connected: 'Home');
      expect(net.networks.map((n) => n.ssid), ['Home', 'New', 'Cafe', 'Office']);
      expect(by('Home').connected, isTrue);
      expect(by('New').sae, isTrue);
      expect(by('New').known, isTrue);
      expect(by('Cafe').security, WifiSecurity.open);
      expect(by('Office').security, WifiSecurity.enterprise);
      expect(net.ipAddress, '192.168.1.20');
    });

    test('joins with a password; a wrong one leaves nothing behind', () async {
      await start();
      await expectLater(net.connect(by('Home')), throwsA(isA<PasswordNeeded>()));
      await expectLater(net.connect(by('Home'), password: 'wrong one'), throwsA(isA<PasswordNeeded>()));
      expect(nm.saved, isEmpty);
      await net.connect(by('Home'), password: 'right password');
      await until(() => by('Home').connected && by('Home').known);
      final sent = nm.manager.calls.last.values.first.asDict()[const DBusString('802-11-wireless-security')]!.asStringVariantDict();
      expect(sent['key-mgmt'], const DBusString('wpa-psk'));
      await net.connect(by('New'), password: 'right password');
      expect(nm.manager.calls.last.values.first.asDict()[const DBusString('802-11-wireless-security')]!.asStringVariantDict()['key-mgmt'], const DBusString('sae'));
    });

    test('a new password for a known network keeps its other settings', () async {
      await start(known: ['Home']);
      await net.connect(by('Home'), password: 'right password');
      final s = nm.saved.values.first.calls.firstWhere((c) => c.name == 'Update').values.first.asDict();
      expect(s[const DBusString('ipv4')]!.asStringVariantDict()['method'], const DBusString('manual'));
    });

    test('off, disconnect, forget, hidden', () async {
      await start(known: ['Home'], connected: 'Home');
      await net.disconnect();
      await until(() => !by('Home').connected);
      await net.forget('Home');
      await until(() => net.savedNetworks.isEmpty);
      await net.connectHidden('Secret', password: 'right password');
      await until(() => net.savedNetworks.contains('Secret'));
      await net.setEnabled(false);
      await until(() => !net.enabled);
      expect(net.networks, isEmpty);
    });

    test('follows NetworkManager when it goes away', () async {
      await start();
      await nm.client.close();
      await until(() => !net.running);
      expect(net.hasWifi, isFalse);
    });
  });

  test('bluetooth: list, pair with a code, battery, forget, off', () async {
    final bluez = FakeBluez();
    await bluez.start(system, nearby: [('Buds', 'audio-headset', true, true, 60), ('Keys', 'input-keyboard', false, false, null), ('', 'phone', false, false, null)]);
    final bt = BluetoothService(system.client());
    addTearDown(bt.dispose);
    await until(() => bt.hasAdapter && bluez.client.ownedNames.isNotEmpty);
    expect(bt.devices.map((d) => d.name), ['Buds', 'Keys']);
    expect(bt.devices.first.battery, 0.6);
    await bt.startScan();
    await until(() => bt.discovering);
    // The agent registers on its own.
    await until(() => bt.enabled);
    await Future<void>.delayed(const Duration(milliseconds: 50));

    final refused = bt.connect(bt.devices.last);
    await until(() => bt.question != null);
    expect((bt.question!.kind, bt.question!.device, bt.question!.code), (PairingKind.confirm, 'Keys', '123456'));
    bt.question!.answer(null);
    await expectLater(refused, throwsA(isA<AppletException>().having((e) => e.message, 'message', 'Pairing was cancelled.')));
    expect(bt.question, isNull);

    final paired = bt.connect(bt.devices.last);
    await until(() => bt.question != null);
    bt.question!.answer('yes');
    await paired;
    await until(() => bt.devices.where((d) => d.connected).length == 2);
    await bt.forget(bt.devices.firstWhere((d) => d.name == 'Keys'));
    await until(() => bt.devices.length == 1);
    await bt.setEnabled(false);
    await until(() => !bt.enabled);
  });

  test('brightness: picks the firmware interface, sends the latest level', () async {
    void make(String n, String type, int max, int now) {
      final d = Directory('${dir.path}/bl/$n')..createSync(recursive: true);
      for (final (f, v) in [('type', type), ('max_brightness', '$max'), ('brightness', '$now')]) {
        File('${d.path}/$f').writeAsStringSync('$v\n');
      }
    }

    make('intel', 'raw', 1000, 1000);
    make('acpi', 'firmware', 200, 100);
    final session = FakeObject('/org/freedesktop/login1/session/auto', {});
    session.onCall = (c) {
      File('${dir.path}/bl/${c.values[1].asString()}/brightness').writeAsStringSync('${c.values[2].asUint32()}');
      return null;
    };
    await system.service('org.freedesktop.login1', [session]);
    final b = BrightnessService(system.client(), sysfs: '${dir.path}/bl', poll: const Duration(milliseconds: 20));
    addTearDown(b.dispose);
    expect(b.level, 0.5);
    await Future.wait([for (var i = 0; i <= 10; i++) b.setLevel(i / 10)]);
    expect(session.calls.last.values[2], const DBusUint32(200));
    expect(session.calls.length, lessThan(5));
    await b.setLevel(0);
    expect(session.calls.last.values[2], const DBusUint32(2)); // never dark
    File('${dir.path}/bl/acpi/brightness').writeAsStringSync('50');
    await until(() => b.level == 0.25);
  });

  test('battery from the kernel, then from UPower once it runs', () async {
    final bat = Directory('${dir.path}/ps/BAT1')..createSync(recursive: true);
    final ac = Directory('${dir.path}/ps/AC')..createSync();
    for (final (f, v) in [('type', 'Battery'), ('capacity', '40'), ('status', 'Discharging'), ('energy_now', '30000'), ('energy_full', '75000'), ('power_now', '15000')]) {
      File('${bat.path}/$f').writeAsStringSync(v);
    }
    File('${ac.path}/type').writeAsStringSync('Mains');
    File('${ac.path}/online').writeAsStringSync('0');
    final p = PowerService(system.client(), sysfs: '${dir.path}/ps');
    addTearDown(p.dispose);
    expect((p.level, p.pluggedIn, p.left), (0.4, false, const Duration(hours: 2)));
    await system.service('org.freedesktop.UPower', [
      FakeObject('/org/freedesktop/UPower', {'org.freedesktop.UPower': {'OnBattery': const DBusBoolean(false)}}),
      FakeObject('/org/freedesktop/UPower/devices/DisplayDevice', {
        'org.freedesktop.UPower.Device': {'IsPresent': const DBusBoolean(true), 'Percentage': const DBusDouble(55), 'State': const DBusUint32(1), 'TimeToFull': const DBusInt64(5400)},
      }),
    ]);
    await until(() => p.level == 0.55);
    expect((p.charging, p.pluggedIn, p.left), (true, true, const Duration(minutes: 90)));
  });

  test('time: zone and automatic; survives the service going idle', () async {
    final td = FakeObject('/org/freedesktop/timedate1', {
      'org.freedesktop.timedate1': {'Timezone': const DBusString('Europe/Sofia'), 'NTP': const DBusBoolean(true), 'CanNTP': const DBusBoolean(true)},
    });
    td.onCall = (c) => switch (c.name) {
          'SetNTP' => () async {
              td.props['org.freedesktop.timedate1']!['NTP'] = c.values.first; // silently, as timedated does
              return DBusMethodSuccessResponse();
            }(),
          'ListTimezones' => Future.value(DBusMethodSuccessResponse([DBusArray.string(['Europe/Paris', 'Europe/Sofia'])])),
          _ => null,
        };
    final service = await system.service('org.freedesktop.timedate1', [td]);
    final t = TimeService(system.client());
    addTearDown(t.dispose);
    await until(() => t.canSet);
    expect((t.zone, t.automatic), ('Europe/Sofia', true));
    expect(await t.zones(), hasLength(2));
    await t.setAutomatic(false);
    await until(() => !t.automatic);
    await service.releaseName('org.freedesktop.timedate1');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(t.canSet, isTrue);
  });

  test('sound: reads a real server, if there is one', () async {
    if (!FileSystemEntity.isFileSync(AudioService.defaultSocket()) && FileStat.statSync(AudioService.defaultSocket()).type == FileSystemEntityType.notFound) {
      return markTestSkipped('no sound server here');
    }
    final a = AudioService();
    addTearDown(a.dispose);
    await until(() => a.running);
    // ignore: avoid_print
    print('outputs: ${[for (final d in a.outputs) '${d.description} ${d.level}']}; inputs: ${[for (final d in a.inputs) d.description]}');
    expect(a.outputs, isNotEmpty);
    final d = a.output!;
    // The level it has already: nothing is heard, and the answer is checked.
    await a.setLevel(d, d.level);
    await a.setMuted(d, d.muted);
    expect(a.output!.level, closeTo(d.level, 0.01));
  });

  group('keyboard', () {
    late List<(String, String, String)> sent;
    late List<int> groups;
    KeyboardService make() => KeyboardService(
          file: File('${dir.path}/keyboard.json'),
          systemDefault: File('${dir.path}/default'),
          configure: ({required layouts, required variants, required options, required rate, required delay}) async {
            sent.add((layouts, variants, options));
            return true;
          },
          select: (g) async => groups.add(g),
        );
    setUp(() {
      sent = [];
      groups = [];
    });

    test('starts with the system\'s layouts; remembers changes', () async {
      File('${dir.path}/default').writeAsStringSync('XKBLAYOUT="us,bg"\nXKBVARIANT=",phonetic"\n');
      var k = make();
      expect(sent.last, ('us,bg', ',phonetic', 'grp:win_space_toggle'));
      k
        ..addSource(const InputSource('de', name: 'German'))
        ..next()
        ..configureKeys(capsKey: CapsKey.escape, switchKey: SwitchKey.altShift);
      expect(sent.last, ('us,bg,de', ',phonetic,', 'grp:alt_shift_toggle,caps:escape'));
      expect(groups.first, 1);
      k.dispose();
      k = make();
      expect((k.active.layout, k.sources.length, k.capsKey), ('bg', 3, CapsKey.escape));
      // The one in use stays in use when the order changes.
      k.moveSource(k.sources[1], -1);
      expect((k.active.layout, k.activeIndex), ('bg', 0));
      k.removeSource(k.active);
      expect(k.sources.map((s) => s.layout), ['us', 'de']);
    });

    test('a source of each window', () {
      File('${dir.path}/default').writeAsStringSync('XKBLAYOUT="us,bg"\n');
      final k = make()..configureKeys(perWindow: true);
      k.windowFocused(1);
      k.groupChanged(1);
      k.windowFocused(2);
      expect(k.active.layout, 'bg'); // new windows go on as before
      k.use(0);
      k.windowFocused(1);
      expect(k.active.layout, 'bg');
      k.windowFocused(2);
      expect(k.active.layout, 'us');
    });

    test('knows the layouts of this computer', () async {
      if (!File('/usr/share/X11/xkb/rules/evdev.xml').existsSync()) return markTestSkipped('no xkb data');
      final all = await make().catalog();
      expect(all, contains(const InputSource('bg', variant: 'bas_phonetic')));
      expect(all.length, greaterThan(300));
    });

    test('a damaged file cannot smuggle in options', () {
      File('${dir.path}/keyboard.json').writeAsStringSync('{"sources":[{"layout":"us,evil"},{"layout":"bg"}]}');
      expect(make().sources.map((s) => s.layout), ['bg']);
    });
  });
}
