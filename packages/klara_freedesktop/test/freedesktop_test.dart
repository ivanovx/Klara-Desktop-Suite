import 'dart:convert';
import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:klara_applets/fakes.dart';
import 'package:klara_applets/klara_applets.dart';
import 'package:klara_freedesktop/klara_freedesktop.dart';

/// A real, private `dbus-daemon`. The bus of package:dbus will not do: it does
/// not tell when a program leaves, and shows signals to others.
class Bus {
  Bus._(this._daemon, this._address);

  final Process _daemon;
  final DBusAddress _address;
  final List<DBusClient> _clients = [];

  static Future<Bus> start(Directory dir) async {
    final p = await Process.start('dbus-daemon', ['--session', '--nofork', '--nopidfile', '--print-address', '--address=unix:path=${dir.path}/bus']);
    return Bus._(p, DBusAddress((await p.stdout.transform(utf8.decoder).transform(const LineSplitter()).first).trim()));
  }

  DBusClient client() {
    final c = DBusClient(_address);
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
    _daemon.kill();
    await _daemon.exitCode;
  }
}

/// Klara on a private session bus, and what it was asked to do.
class Desk {
  Desk._(this.dir, this.bus);

  static Future<Desk> start({Future<void> Function(Desk d)? before}) async {
    final dir = Directory.systemTemp.createTempSync('klara_fd_');
    final d = Desk._(dir, await Bus.start(dir));
    await before?.call(d);
    d.host = AppletHost([ControlCenterApplet()], file: File('${dir.path}/applets.json'));
    d.all = FreedesktopServices(
      applets: d.host,
      notifications: NotificationService(bannerTime: const Duration(milliseconds: 150), activationToken: () async => 'token')..onOpen = (n) => d.did.add('open ${n.summary}'),
      files: FileManagerService(
        showFolder: (f) => d.did.add('folder $f'),
        showItems: (f, i) => d.did.add('items $f ${i.map((p) => p.substring(f.length + 1)).join(',')}'),
        showInfo: (p) => d.did.add('info $p'),
      ),
      screenSaver: ScreenSaverService(lock: () => d.did.add('lock'), onActivity: () => d.did.add('activity')),
      connect: d.bus.client,
    );
    await d.all.start();
    return d;
  }

  final Directory dir;
  final Bus bus;
  final List<String> did = [];
  late final AppletHost host;
  late final FreedesktopServices all;
  NotificationService get notes => all.notifications;

  Future<void> close() async {
    await all.dispose();
    host.dispose();
    await bus.close();
    dir.deleteSync(recursive: true);
  }
}

Future<void> until(bool Function() test, [String? what]) async {
  final end = DateTime.now().add(const Duration(seconds: 5));
  while (!test()) {
    if (DateTime.now().isAfter(end)) fail('timed out: ${what ?? 'until'}');
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

/// A program on the bus.
class Program {
  Program(this.client);
  final DBusClient client;

  Future<List<DBusValue>> call(String name, String path, String method, [List<DBusValue> args = const [], String? interface]) async =>
      (await client.callMethod(destination: name, path: DBusObjectPath(path), interface: interface ?? name, name: method, values: args)).returnValues;

  Future<int> notify(String summary, {String body = '', int replaces = 0, List<String> actions = const [], Map<String, DBusValue> hints = const {}, int timeout = -1}) async => (await call(
        'org.freedesktop.Notifications',
        '/org/freedesktop/Notifications',
        'Notify',
        [const DBusString('test'), DBusUint32(replaces), const DBusString(''), DBusString(summary), DBusString(body), DBusArray.string(actions), DBusDict.stringVariant(hints), DBusInt32(timeout)],
      ))
          .first
          .asUint32();

  /// Signals of the notification service, as `Name(args)`.
  List<String> listen() {
    final out = <String>[];
    DBusSignalStream(client, interface: 'org.freedesktop.Notifications').listen((s) => out.add('${s.name}(${s.values.map((v) => v.toNative()).join(',')})'));
    return out;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Desk d;

  group('notifications', () {
    late Program p;
    late List<String> heard;
    setUp(() async {
      d = await Desk.start();
      p = Program(d.bus.client());
      heard = p.listen();
      await p.client.ping();
    });
    tearDown(() => d.close());

    test('a banner that leaves stays in the list; the id is kept for a new version', () async {
      final id = await p.notify('Hello');
      expect(d.notes.banners.single.summary, 'Hello');
      expect(d.notes.unread, 1);
      expect(await p.notify('Hello again', replaces: id), id);
      expect(d.notes.all.single.summary, 'Hello again');
      await until(() => d.notes.banners.isEmpty);
      expect(d.notes.all, hasLength(1));
      expect(heard, isEmpty);
    });

    test('transient ones are gone with their banner; critical ones wait', () async {
      final id = await p.notify('Volume', hints: {'transient': const DBusBoolean(true)});
      await p.notify('Battery', hints: {'urgency': const DBusByte(2)});
      await until(() => heard.isNotEmpty);
      expect(heard, ['NotificationClosed($id,1)']);
      expect(d.notes.banners.single.summary, 'Battery');
    });

    test('the pointer holds a banner', () async {
      final id = await p.notify('Read me');
      d.notes.hold(id, true);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(d.notes.banners, hasLength(1));
      d.notes.hold(id, false);
      await until(() => d.notes.banners.isEmpty);
    });

    test('actions reach the program, with a token to come to the front', () async {
      final id = await p.notify('Call', actions: ['default', 'Open', 'answer', 'Answer', 'odd']);
      final n = d.notes.all.single;
      expect(n.buttons, [('answer', 'Answer')]);
      await d.notes.invoke(n, 'answer');
      await until(() => heard.length == 3);
      expect(heard, ['ActivationToken($id,token)', 'ActionInvoked($id,answer)', 'NotificationClosed($id,2)']);
      expect(d.notes.all, isEmpty);

      await p.notify('Plain');
      await d.notes.invoke(d.notes.all.single, 'default');
      expect(d.did, ['open Plain']);
    });

    test('programs cannot touch or overhear those of others', () async {
      final other = Program(d.bus.client());
      final overheard = other.listen();
      await other.client.ping();
      final id = await p.notify('Mine');
      expect(await other.notify('Fake', replaces: id), isNot(id));
      await other.call('org.freedesktop.Notifications', '/org/freedesktop/Notifications', 'CloseNotification', [DBusUint32(id)]);
      expect(d.notes.all.map((n) => n.summary), ['Fake', 'Mine']);
      await p.call('org.freedesktop.Notifications', '/org/freedesktop/Notifications', 'CloseNotification', [DBusUint32(id)]);
      await until(() => heard.isNotEmpty);
      expect(heard, ['NotificationClosed($id,3)']);
      await other.client.ping();
      expect(overheard, isEmpty);
    });

    test('Do Not Disturb keeps banners away, not notifications; it is remembered', () async {
      final a = d.all.notificationsApplet..quiet = true;
      await p.notify('Later');
      expect(d.notes.banners, isEmpty);
      expect(d.notes.all, hasLength(1));
      await p.notify('Fire', hints: {'urgency': const DBusByte(2)});
      expect(d.notes.banners.single.summary, 'Fire');
      expect(a.pref('quiet', false), isTrue);
    });

    test('nonsense in the hints is ignored, a wrong call is refused', () async {
      await p.notify('x', timeout: 0, hints: {
        'urgency': const DBusString('high'),
        'value': const DBusInt32(250),
        'image-data': DBusStruct([const DBusInt32(9000), const DBusInt32(9000), const DBusInt32(1), const DBusBoolean(true), const DBusInt32(8), const DBusInt32(4), DBusArray.byte(const [1, 2])]),
        'image-path': const DBusString('file://%zz'),
      });
      final n = d.notes.all.single;
      expect((n.urgency, n.progress, n.image, n.imagePath), (Urgency.normal, 100, null, null));
      await expectLater(p.call('org.freedesktop.Notifications', '/org/freedesktop/Notifications', 'Notify', [const DBusString('x')]), throwsA(isA<DBusInvalidArgsException>()));
      await expectLater(p.call('org.freedesktop.Notifications', '/org/freedesktop/Notifications', 'Nope'), throwsA(isA<DBusUnknownMethodException>()));
    });

    test('opening the list takes the banners away and counts as reading', () async {
      await p.notify('Seen', timeout: 0);
      d.all.notificationsApplet.onOpened();
      expect((d.notes.banners.length, d.notes.all.length, d.notes.unread), (0, 1, 0));
    });

    test('at most 100 are kept', () async {
      for (var i = 0; i < 103; i++) {
        d.notes.post((id) => AppNotification(id: id, summary: '$i', time: DateTime.now()));
      }
      expect(d.notes.all, hasLength(100));
      expect(d.notes.banners.map((n) => n.summary), ['102', '101', '100']);
    });
  });

  test('pictures: rows with padding, transparency, the right size of an icon', () {
    final p = Pixels.fromHint(DBusStruct([const DBusInt32(1), const DBusInt32(2), const DBusInt32(8), const DBusBoolean(false), const DBusInt32(8), const DBusInt32(3), DBusArray.byte(const [1, 2, 3, 0, 0, 0, 0, 0, 4, 5, 6])]))!;
    expect(p.rgba, [1, 2, 3, 255, 4, 5, 6, 255]);
    DBusValue icon(int side, int a) => DBusStruct([DBusInt32(side), DBusInt32(side), DBusArray.byte([for (var i = 0; i < side * side; i++) ...[a, 255, 0, 0]])]);
    final icons = DBusArray(DBusSignature('(iiay)'), [icon(16, 51), icon(48, 255), icon(32, 51), icon(64, 255)]);
    final i = Pixels.fromIcons(icons, size: 32)!;
    expect(i.width, 32);
    expect(i.rgba.sublist(0, 4), [51, 0, 0, 51]);
    expect(Pixels.fromIcons(icons, size: 100)!.width, 64);
  });

  test('markup shows, the rest stays as written', () {
    String plain(String s) => notificationText(s).map((x) => (x as TextSpan).text).join();
    expect(plain('a &lt; b &amp;&#33; <b>bold</b> <a href="x">link</a><img src="y"/>'), 'a < b &! bold link');
    expect(plain('if 1 < 2 && 3 > 2 </u> &nope; &#1114112;'), 'if 1 < 2 && 3 > 2  &nope; &#1114112;');
    expect((notificationText('x <b>y</b>')[1] as TextSpan).style!.fontWeight, FontWeight.w700);
  });

  test('files: folders, items together, properties, and nothing that is not there', () async {
    d = await Desk.start();
    final p = Program(d.bus.client());
    final dir = '${d.dir.path}/a b';
    Directory(dir).createSync();
    for (final f in ['ю.txt', '2']) {
      File('$dir/$f').createSync();
    }
    Future<void> call(String m, List<String> uris) => p.call('org.freedesktop.FileManager1', '/org/freedesktop/FileManager1', m, [DBusArray.string(uris), const DBusString('')]);
    await call('ShowItems', [Uri.file('$dir/ю.txt').toString(), 'file://localhost${Uri.file('$dir/2').path}', 'file:///nope', 'http://x/y']);
    await call('ShowFolders', ['${Uri.file(dir)}/']);
    await call('ShowItemProperties', [Uri.file('$dir/2').toString()]);
    expect(d.did, ['items $dir ю.txt,2', 'folder $dir', 'info $dir/2']);
    await expectLater(call('ShowItems', ['file://elsewhere/etc/passwd']), throwsA(isA<DBusMethodResponseException>()));
    await d.close();
  });

  test('screen: inhibitors end with their program, nobody unlocks', () async {
    d = await Desk.start();
    final s = d.all.screenSaver;
    const name = 'org.freedesktop.ScreenSaver', path = '/org/freedesktop/ScreenSaver';
    final film = Program(d.bus.client()), call = Program(d.bus.client());
    final a = (await film.call(name, path, 'Inhibit', const [DBusString('mpv'), DBusString('film')])).first;
    await call.call(name, '/ScreenSaver', 'Inhibit', const [DBusString('chat'), DBusString('call')]);
    expect(s.inhibitors, [('mpv', 'film'), ('chat', 'call')]);
    await call.call(name, path, 'UnInhibit', [a]); // not its own
    expect(s.inhibitors, hasLength(2));
    await film.call(name, path, 'UnInhibit', [a]);
    expect(s.inhibited, isTrue);
    await call.client.close();
    await until(() => !s.inhibited, 'inhibitor gone');

    final heard = <DBusValue>[];
    DBusSignalStream(film.client, interface: name, name: 'ActiveChanged', path: DBusObjectPath(path)).listen((x) => heard.add(x.values.single));
    await film.client.ping();
    await film.call(name, path, 'Lock');
    s.active = true;
    expect(await film.call(name, path, 'GetActive'), [const DBusBoolean(true)]);
    expect(await film.call(name, path, 'SetActive', const [DBusBoolean(false)]), [const DBusBoolean(false)]);
    expect(s.active, isTrue);
    await until(() => heard.isNotEmpty);
    expect(heard, [const DBusBoolean(true)]);
    expect(d.did, ['lock']);
    await d.close();
  });

  group('status items', () {
    const sni = 'org.kde.StatusNotifierItem';
    late FakeObject item, menu;
    late DBusClient program;
    DBusValue node(int id, Map<String, DBusValue> p, [List<DBusValue> children = const []]) =>
        DBusStruct([DBusInt32(id), DBusDict.stringVariant(p), DBusArray.variant(children)]);

    Future<void> appear() async {
      program = d.bus.client();
      item = FakeObject('/StatusNotifierItem', {
        sni: {'Id': const DBusString('sync'), 'Title': const DBusString('File Sync'), 'Status': const DBusString('Active'), 'IconName': const DBusString('sync'), 'Menu': DBusObjectPath('/menu')},
      });
      menu = FakeObject('/menu', {}, onCall: (c) => switch (c.name) {
            'GetLayout' => Future.value(DBusMethodSuccessResponse([
                const DBusUint32(1),
                node(0, {'children-display': const DBusString('submenu')}, [
                  node(1, {'label': const DBusString('_Pause')}),
                  node(2, {'type': const DBusString('separator')}),
                  node(3, {'label': const DBusString('Secret'), 'visible': const DBusBoolean(false)}),
                  node(4, {'label': const DBusString('Start__up'), 'toggle-type': const DBusString('checkmark'), 'toggle-state': const DBusInt32(1)}),
                  node(5, {'label': const DBusString('More'), 'children-display': const DBusString('submenu')}, [node(6, {'label': const DBusString('Deep'), 'enabled': const DBusBoolean(false)})]),
                ]),
              ])),
            _ => null,
          });
      await program.registerObject(item);
      await program.registerObject(menu);
      await program.callMethod(destination: StatusItemsService.busName, path: DBusObjectPath('/StatusNotifierWatcher'), interface: StatusItemsService.busName, name: 'RegisterStatusNotifierItem', values: const [DBusString('/StatusNotifierItem')]);
    }

    setUp(() async => d = await Desk.start());
    tearDown(() => d.close());

    test('come, change, keep their place and go with their program', () async {
      await appear();
      await until(() => d.host.byId('item.sync') != null);
      expect(d.host.visible.first.name, 'File Sync');
      d.host.move('item.sync');
      expect(d.host.applets.last.id, 'item.sync');

      item.props[sni]!['Status'] = const DBusString('Passive');
      await item.emitSignal(sni, 'NewStatus', const [DBusString('Passive')]);
      await until(() => !d.host.visible.any((a) => a.id == 'item.sync'), 'hidden while passive');
      await program.close();
      await until(() => d.host.byId('item.sync') == null);

      await appear();
      await until(() => d.host.byId('item.sync') != null);
      expect(d.host.applets.last.id, 'item.sync');
      final names = await Program(program).call(StatusItemsService.busName, '/StatusNotifierWatcher', 'Get', const [DBusString(StatusItemsService.busName), DBusString('RegisteredStatusNotifierItems')], 'org.freedesktop.DBus.Properties');
      expect(names.single.asVariant().asStringArray().single, endsWith('/StatusNotifierItem'));
    });

    test('the menu is read, and a click goes back', () async {
      await appear();
      await until(() => d.host.byId('item.sync') != null);
      final a = d.host.byId('item.sync')! as StatusItemApplet;
      expect(a.onPressed(), isFalse);
      a.onOpened();
      await until(() => a.item.menu != null);
      final m = a.item.menu!.children;
      expect(m.map((n) => (n.id, n.label, n.separator, n.checked)), [(1, 'Pause', false, null), (2, '', true, null), (4, 'Start_up', false, true), (5, 'More', false, null)]);
      expect(m.last.children.single.enabled, isFalse);
      await a.item.click(m.first);
      final e = menu.calls.where((c) => c.name == 'Event').last;
      expect((e.signature.value, e.values[0], e.values[1]), ('isvu', const DBusInt32(1), const DBusString('clicked')));
    });

    test('one without an object is not shown', () async {
      final p = Program(d.bus.client());
      await p.call(StatusItemsService.busName, '/StatusNotifierWatcher', 'RegisterStatusNotifierItem', const [DBusString('/nothing')]);
      await expectLater(p.call(StatusItemsService.busName, '/StatusNotifierWatcher', 'RegisterStatusNotifierItem', const [DBusString('/not a path')]), throwsA(isA<DBusInvalidArgsException>()));
      await until(() => d.all.statusItems.items.isEmpty);
      expect(d.host.applets.where((a) => a.id.startsWith('item.')), isEmpty);
    });
  });

  test('players: found when already there, the playing one first, media keys', () async {
    const root = 'org.mpris.MediaPlayer2', player = '$root.Player';
    FakeObject make(String name, String status, String title) => FakeObject('/org/mpris/MediaPlayer2', {
          root: {'Identity': DBusString(name)},
          player: {
            'PlaybackStatus': DBusString(status),
            'CanGoNext': const DBusBoolean(true),
            'Metadata': DBusDict.stringVariant({'xesam:title': DBusString(title), 'xesam:artist': DBusArray.string(const ['A', 'B']), 'mpris:artUrl': const DBusString('https://x/y.png')}),
          },
        });
    final one = make('One', 'Paused', 'First'), two = make('Two', 'Paused', 'Second');
    d = await Desk.start(before: (d) async {
      await d.bus.service('$root.one', [one]);
    });
    final m = d.all.media;
    await until(() => m.current != null);
    expect((m.current!.title, m.current!.artist, m.current!.cover), ('First', 'A, B', null));
    expect(d.all.mediaApplet.active, isFalse);

    final c = await d.bus.service('$root.two.instance7', [two]);
    await until(() => m.players.length == 2);
    await two.change(player, {'PlaybackStatus': const DBusString('Playing')});
    await until(() => m.current!.name == 'Two');
    const key = KeyDownEvent(physicalKey: PhysicalKeyboardKey.mediaTrackNext, logicalKey: LogicalKeyboardKey.mediaTrackNext, timeStamp: Duration.zero);
    expect(d.all.mediaApplet.handleKey(key), isTrue);
    await until(() => two.calls.any((c) => c.name == 'Next'));
    await c.close();
    await until(() => m.current!.name == 'One');
    await d.close();
  });

  test('another desktop has the names: Klara leaves them and says so', () async {
    d = await Desk.start(before: (d) => d.bus.service('org.freedesktop.Notifications', []));
    expect(d.all.names, isNot(contains('org.freedesktop.Notifications')));
    expect(d.all.names, contains('org.freedesktop.ScreenSaver'));
    expect(d.all.notificationsApplet.available, isFalse);
    expect(d.all.notificationsApplet.unavailableReason, contains('Another program'));
    await d.close();
  });

  testWidgets('a banner: text, button, close', (t) async {
    final s = NotificationService();
    var used = '';
    s.onOpen = (n) => used = n.summary;
    await t.pumpWidget(WidgetsApp(color: const Color(0xFFFFFFFF), builder: (_, _) => Overlay.wrap(child: Align(alignment: Alignment.topRight, child: NotificationBanners(service: s)))));
    s.post((id) => AppNotification(id: id, summary: 'Mail', body: 'From <b>Ana</b>', actions: const [('reply', 'Reply')], time: DateTime.now()));
    await t.pumpAndSettle();
    expect(find.text('From Ana', findRichText: true), findsOneWidget);
    expect(find.text('Reply'), findsOneWidget);
    await t.tap(find.text('Mail'));
    await t.pumpAndSettle();
    expect(used, 'Mail');
    expect(find.text('Mail'), findsNothing);
    s.dispose();
  });
}
