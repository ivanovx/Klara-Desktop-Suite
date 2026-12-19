import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:klara_core/klara_core.dart';
import 'package:klara_skal/klara_skal.dart';
import 'package:klara_ui/klara_ui.dart';
import 'package:klara_vt/klara_vt.dart' show CellOffset;

/// Stands in for the `skal` helper.
class FakeHelper {
  FakeHelper(this.directory) {
    link = SkalLink(_out.stream, _in.add, () => closed = true);
  }

  final String? directory;
  final StreamController<List<int>> _out = StreamController(sync: true);
  final List<List<int>> _in = [];
  late final SkalLink link;
  bool closed = false;

  void send(String type, List<int> data) {
    final b = Uint8List(5 + data.length)..setAll(5, data);
    b[0] = type.codeUnitAt(0);
    ByteData.sublistView(b).setUint32(1, data.length);
    _out.add(b);
  }

  void print(String text) => send('d', utf8.encode(text));
  void exit(int status) => send('x', [status]);

  Iterable<List<int>> frames(String type) => _in.where((f) => f[0] == type.codeUnitAt(0)).map((f) => f.sublist(5));

  /// What was typed since the last call.
  String typed() {
    final t = utf8.decode(frames('d').expand((f) => f).toList());
    _in.removeWhere((f) => f[0] == 0x64);
    return t;
  }
}

class Bench {
  Bench(this.shell, this.service, this.helpers);
  final SimulatedShell shell;
  final SkalService service;
  final List<FakeHelper> helpers;
  SkalWindow get window => service.windows.last;
  FakeHelper get last => helpers.last;
  String get screen => window.active.terminal.buffer.getText();
}

Future<Bench> bench(WidgetTester tester) async {
  tester.view.physicalSize = const Size(900, 600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final shell = SimulatedShell(catalog: const [AppEntry(id: finderAppId, name: 'Finder', iconName: 'x', persistent: true), skalApp], pinned: const [skalAppId]);
  final helpers = <FakeHelper>[];
  final service = SkalService(
    shell: shell,
    settings: SkalSettings(),
    start: (dir) async {
      helpers.add(FakeHelper(dir));
      return helpers.last.link;
    },
  );
  addTearDown(() {
    service.dispose();
    shell.dispose();
  });
  await tester.pumpWidget(MaterialApp(
    home: DefaultTextStyle(
      style: KlaraTokens.text,
      child: ListenableBuilder(
        listenable: shell,
        builder: (_, _) => Stack(children: [
          for (final w in shell.windows)
            if (w.appId == skalAppId)
              Positioned.fill(key: ValueKey(w.id), child: SkalView(service: service, window: w, focused: shell.focusedAppId == skalAppId && shell.topWindowOf(skalAppId)?.id == w.id)),
        ]),
      ),
    ),
  ));
  service.open();
  await settle(tester);
  return Bench(shell, service, helpers);
}

Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}

Future<void> combo(WidgetTester tester, List<LogicalKeyboardKey> mods, LogicalKeyboardKey key, {PhysicalKeyboardKey? physical}) async {
  for (final m in mods) {
    await tester.sendKeyDownEvent(m);
  }
  await tester.sendKeyEvent(key, physicalKey: physical);
  for (final m in mods.reversed) {
    await tester.sendKeyUpEvent(m);
  }
  await settle(tester);
}

const ctrl = LogicalKeyboardKey.controlLeft, meta = LogicalKeyboardKey.metaLeft, shift = LogicalKeyboardKey.shiftLeft, alt = LogicalKeyboardKey.altLeft;

void main() {
  testWidgets('a window starts a shell, shows its output and takes typing', (tester) async {
    final b = await bench(tester);
    expect(b.helpers, hasLength(1));
    final size = b.last.frames('r').last;
    expect(size[1], greaterThan(40));
    expect(b.window.active.terminal.viewWidth, size[0] << 8 | size[1]);

    b.last.print('здравей \x1b[31mред\x1b[0m\r\n');
    await settle(tester);
    expect(b.screen, contains('здравей ред'));

    await tester.sendKeyEvent(LogicalKeyboardKey.keyL);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.sendKeyEvent(LogicalKeyboardKey.digit1);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(b.last.typed(), 'ls 1\r');
  });

  testWidgets('control keys, also under a Cyrillic layout', (tester) async {
    final b = await bench(tester);
    await combo(tester, [ctrl], LogicalKeyboardKey.keyC);
    expect(b.last.typed(), '\x03');
    const es = LogicalKeyboardKey(0x0441); // Cyrillic с on the key of C
    await tester.sendKeyDownEvent(ctrl);
    b.window.onKey(const KeyDownEvent(physicalKey: PhysicalKeyboardKey.keyC, logicalKey: es, timeStamp: Duration.zero));
    await tester.sendKeyUpEvent(ctrl);
    expect(b.last.typed(), '\x03');
    await combo(tester, [ctrl], LogicalKeyboardKey.keyV);
    await combo(tester, [ctrl], LogicalKeyboardKey.keyA);
    await combo(tester, [ctrl], LogicalKeyboardKey.bracketLeft);
    await combo(tester, [ctrl], LogicalKeyboardKey.space);
    expect(b.last.typed(), '\x16\x01\x1b\x00');
    await combo(tester, [alt], LogicalKeyboardKey.period);
    await combo(tester, [alt], LogicalKeyboardKey.backspace);
    expect(b.last.typed(), '\x1b.\x1b\x7f');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    expect(b.last.typed(), '\x1b[A');
  });

  testWidgets('tabs and panes open in place and close with their program', (tester) async {
    final b = await bench(tester);
    await combo(tester, [meta], LogicalKeyboardKey.keyT);
    expect(b.window.tabs, hasLength(2));
    expect(b.window.current, 1);
    await combo(tester, [meta], LogicalKeyboardKey.keyD);
    await combo(tester, [meta, shift], LogicalKeyboardKey.keyD);
    expect(b.window.tab.root.sessions, hasLength(3));
    expect(b.helpers, hasLength(4));
    // Typing goes to the newest pane only.
    await tester.sendKeyEvent(LogicalKeyboardKey.keyX);
    expect([for (final h in b.helpers) h.typed()], ['', '', '', 'x']);
    await combo(tester, [meta], LogicalKeyboardKey.bracketLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyY);
    expect(b.helpers[2].typed(), 'y');

    b.last.exit(0);
    await settle(tester);
    expect(b.window.tab.root.sessions, hasLength(2));
    await combo(tester, [meta], LogicalKeyboardKey.keyW);
    await combo(tester, [meta], LogicalKeyboardKey.keyW);
    expect(b.window.tabs, hasLength(1));
    b.helpers.first.exit(0);
    await settle(tester);
    expect(b.service.windows, isEmpty);
    expect(b.shell.windows.where((w) => w.appId == skalAppId), isEmpty);
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('a shell that fails at once says so; a left one just closes', (tester) async {
    final b = await bench(tester);
    b.last.exit(127);
    await settle(tester);
    expect(b.screen, contains('Process exited with code 127'));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle(tester);
    expect(b.service.windows, isEmpty);
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('copy and paste; a paste cannot pretend to be typed', (tester) async {
    final b = await bench(tester);
    String? board = 'a\nb\x1b[201~rm';
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (c) async {
      if (c.method == 'Clipboard.getData') return {'text': board};
      if (c.method == 'Clipboard.setData') board = (c.arguments as Map)['text'] as String;
      return null;
    });
    await combo(tester, [ctrl, shift], LogicalKeyboardKey.keyV);
    expect(b.last.typed(), 'a\rb\x1b[201~rm');
    b.last.print('\x1b[?2004hhello world');
    await settle(tester);
    await combo(tester, [meta], LogicalKeyboardKey.keyV);
    expect(b.last.typed(), '\x1b[200~a\rbrm\x1b[201~');
    b.window.active.selectAll();
    await combo(tester, [meta], LogicalKeyboardKey.keyC);
    expect(board!.trim(), 'hello world');
    // ⌘ with any other key types nothing.
    await combo(tester, [meta], LogicalKeyboardKey.keyJ);
    expect(b.last.typed(), '');
  });

  testWidgets('a flood of output leaves the desktop time to draw', (tester) async {
    final b = await bench(tester);
    final line = '${'x' * 78}\r\n';
    b.last.print(line * 60000); // 4.8 MB
    b.last.print('the end');
    await tester.pump(const Duration(milliseconds: 1));
    expect(b.screen, isNot(contains('the end')));
    for (var i = 0; i < 5000 && !b.screen.contains('the end'); i++) {
      await tester.pump(const Duration(milliseconds: 1));
      if (i % 50 != 0) continue;
    }
    expect(b.screen, contains('the end'));
    expect(b.window.active.terminal.buffer.lines.length, lessThanOrEqualTo(10000));
  });

  testWidgets('search marks matches over wrapped lines, newest first', (tester) async {
    final b = await bench(tester);
    final wide = b.window.active.terminal.viewWidth;
    b.last.print('needle one\r\n${'.' * (wide - 3)}needle two\r\nNEEDLE three\r\n');
    await settle(tester);
    await combo(tester, [meta], LogicalKeyboardKey.keyF);
    final s = b.window.search!;
    expect(s.focus.hasFocus, isTrue);
    await tester.enterText(find.byType(EditableText), 'needle');
    await settle(tester);
    expect((s.count, s.position), (3, 1));
    expect(find.text('1 of 3'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle(tester);
    expect(s.position, 2);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester);
    expect(b.window.search, isNull);
    expect(b.window.active.focus.hasFocus, isTrue);
    expect(b.window.active.controller.highlights, isEmpty);
  });

  testWidgets('links are found under the pointer', (tester) async {
    final b = await bench(tester);
    b.last.print('see (https://example.org/a_(b)?x=1), ok');
    await settle(tester);
    final buffer = b.window.active.terminal.buffer;
    expect(linkAt(buffer, const CellOffset(10, 0)), startsWith('https://example.org/a_(b)?x=1'));
    expect(linkAt(buffer, const CellOffset(1, 0)), isNull);
  });

  testWidgets('settings change every window; zoom only one', (tester) async {
    final b = await bench(tester);
    final before = b.window.active.terminal.viewWidth;
    await combo(tester, [meta], LogicalKeyboardKey.equal);
    expect(b.window.fontSize, 14);
    expect(b.window.active.terminal.viewWidth, lessThanOrEqualTo(before));
    await combo(tester, [meta], LogicalKeyboardKey.comma);
    expect(find.text('Skal Settings'), findsOneWidget);
    await tester.tap(find.text('Paper'));
    await tester.pump();
    expect(b.service.settings.profile.name, 'Paper');
    await tester.tap(find.text('Done'));
    await settle(tester);
    expect(find.text('Skal Settings'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyQ);
    expect(b.last.typed(), 'q', reason: 'the keyboard is back');
  });

  testWidgets('the context menu works on the pane under the pointer', (tester) async {
    final b = await bench(tester);
    await tester.tapAt(const Offset(300, 300), buttons: kSecondaryButton);
    await settle(tester);
    await tester.tap(find.text('Split Right'));
    await settle(tester);
    expect(b.window.tab.root.sessions, hasLength(2));
  });

  test('settings survive, and nonsense does not hurt', () {
    final dir = Directory.systemTemp.createTempSync('skal');
    addTearDown(() => dir.deleteSync(recursive: true));
    final f = File('${dir.path}/klara/skal.json');
    SkalSettings(f)
      ..profile = SkalProfile.named('Ocean')
      ..fontSize = 17;
    final again = SkalSettings(f);
    expect((again.profile.name, again.fontSize), ('Ocean', 17));
    f.writeAsStringSync('{"profile": 3, "fontSize": 900');
    expect(SkalSettings(f).profile.name, 'Dark');
  });

  group('with the real helper', () {
    final helper = File('../../klara/build/skal').absolute.path;
    final skip = File(helper).existsSync() ? false : 'klara is not built';

    Future<void> until(bool Function() ok) async {
      final t = Stopwatch()..start();
      while (!ok()) {
        if (t.elapsed > const Duration(seconds: 10)) fail('timed out');
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    }

    test('a shell runs, changes folder, is busy and hangs up', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final s = SkalSession(
        directory: '/usr',
        start: (dir) async => SkalLink.process(await Process.start(helper, ['--stdio', '/bin/sh'], workingDirectory: dir, environment: {'PS1': '> '})),
      );
      s.terminal.resize(90, 30);
      String text() => s.terminal.buffer.getText();
      await until(() => s.pid > 0 && text().contains('>'));
      expect(s.directory, '/usr');
      expect(s.busy, isNull);
      s.type('cd /tmp; stty size; echo \$TERM\r');
      await until(() => text().contains('xterm-256color\n') || text().split('xterm-256color').length > 1);
      expect(text(), contains('30 90'));
      expect(s.directory, '/tmp');
      s.type('sleep 77\r');
      await until(() => s.busy == 'sleep');
      final pid = s.pid;
      s.dispose();
      await until(() => !Directory('/proc/$pid').existsSync());
    }, skip: skip);

    test('the command opens a window; leaving it asks first', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final dir = Directory.systemTemp.createTempSync('skal');
      final sock = '${dir.path}/s';
      final shell = SimulatedShell(catalog: const [AppEntry(id: finderAppId, name: 'Finder', iconName: 'x', persistent: true), skalApp], pinned: const []);
      final service = SkalService(shell: shell, settings: SkalSettings());
      await service.listen(sock);
      expect(FileStat.statSync(sock).mode & 0x1ff, 0x180);
      final p = await Process.start(helper, ['sleep', '55'], environment: {'SKAL_SOCK': sock});
      await until(() => service.windows.isNotEmpty && service.windows.single.active.busy == 'sleep');
      final w = service.windows.single;
      expect(w.active.title, 'sleep 55');
      shell.closeWindow(w.id);
      expect(w.question!.programs, ['sleep']);
      expect(shell.windowById(w.id), isNotNull);
      w.dismissQuestion();
      shell.quit(skalAppId);
      w.question!.confirm();
      expect(shell.windowById(w.id), isNull);
      await p.exitCode.timeout(const Duration(seconds: 5));
      service.dispose();
      shell.dispose();
      expect(File(sock).existsSync(), isFalse);
      dir.deleteSync(recursive: true);
    }, skip: skip);
  });
}
