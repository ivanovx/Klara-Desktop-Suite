import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:klara_applets/klara_applets.dart';
import 'package:klara_applets/testing.dart';
import 'package:klara_ui/klara_ui.dart';

/// The least an applet has to be: name, icon, content.
class Plain extends AppletBase {
  Plain(this.id, {this.there = true, this.isActive = true});
  @override
  final String id;
  final bool there, isActive;
  @override
  String get name => 'Name of $id';
  @override
  bool get available => there;
  @override
  bool get active => isActive;
  @override
  Widget buildIcon(BuildContext context, AppletStyle style) => Text('icon $id');
  @override
  Widget buildContent(BuildContext context, VoidCallback close) => Text('content $id');
}

void main() {
  late Directory dir;
  late File file;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('klara_applets_');
    file = File('${dir.path}/applets.json');
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Future<void> show(WidgetTester t, Widget w) => t.pumpWidget(WidgetsApp(color: const Color(0xFFFFFFFF), builder: (_, __) => Overlay.wrap(child: Center(child: w))));

  test('host: order, visibility and preferences survive; new applets find their place', () {
    final h = AppletHost([Plain('a'), Plain('b'), Plain('gone', there: false), Plain('idle', isActive: false), Plain('c')], file: file);
    expect(h.visible.map((a) => a.id), ['a', 'b', 'idle', 'c']);
    h.byId('idle')!.show = AppletShow.whenActive;
    h.move('c', before: 'a');
    h.byId('b')!.show = AppletShow.never;
    (h.byId('a')! as Plain).setPref('size', 2);
    expect(h.visible.map((a) => a.id), ['c', 'a']);
    h.dispose(); // writes at once

    final again = AppletHost([Plain('a'), Plain('new'), Plain('b'), Plain('gone'), Plain('idle'), Plain('c')], file: file);
    expect(again.applets.map((a) => a.id), ['c', 'a', 'new', 'b', 'gone', 'idle']);
    expect(again.byId('b')!.show, AppletShow.never);
    expect((again.byId('a')! as Plain).pref('size', 0.0), 2.0);
    again.dispose();
  });

  test('host: one that comes later finds its place again, also after a restart', () {
    final h = AppletHost([Plain('a'), Plain('b')], file: file)
      ..add(Plain('x'))
      ..add(Plain('y'), before: 'b');
    expect(h.applets.map((a) => a.id), ['x', 'a', 'y', 'b']);
    h
      ..move('x', before: 'b')
      ..remove('x')
      ..move('y', before: 'a'); // while x is away
    expect(h.applets.map((a) => a.id), ['y', 'a', 'b']);
    h.dispose();

    final again = AppletHost([Plain('a'), Plain('b')], file: file)
      ..add(Plain('x'))
      ..add(Plain('y'));
    expect(again.applets.map((a) => a.id), ['y', 'x', 'a', 'b']); // x still follows y
    again.dispose();
  });

  test('a damaged file gives the defaults', () {
    file.writeAsStringSync('{"order": 3');
    final h = AppletHost([Plain('a')], file: file);
    expect(h.visible, hasLength(1));
    h.dispose();
  });

  testWidgets('every applet gets a frame; a failed action says why in it', (t) async {
    final a = Plain('a');
    final h = AppletHost([a], file: file);
    await show(t, Builder(builder: (context) => a.buildPanel(context, () {})));
    expect(find.text('Name of a'), findsOneWidget);
    expect(find.text('content a'), findsOneWidget);
    expect(await a.run(() async => throw const AppletException('No such luck.')), isFalse);
    await t.pump();
    expect(find.text('No such luck.'), findsOneWidget);
    expect(await a.run(() async {}), isTrue);
    await t.pump();
    expect(find.text('No such luck.'), findsNothing);
    h.dispose();
  });

  group('clock', () {
    final t0 = DateTime(2026, 12, 18, 15, 4, 5); // a Friday
    late KlaraApplets all;
    setUp(() => all = offlineApplets(dir));
    tearDown(() => all.dispose());

    test('formats', () {
      final c = all.clock..language = 'en_US';
      expect(c.barText(t0), 'Fri Dec 18  3:04 PM');
      c
        ..use24h = true
        ..showSeconds = true;
      expect(c.barText(t0), 'Fri Dec 18  15:04:05');
      c
        ..language = 'bg'
        ..showSeconds = false;
      expect(c.barText(t0), 'пт 18 декември  15:04');
      expect(c.firstDay, DateTime.monday);
      c
        ..showDate = false
        ..showWeekday = false;
      expect(c.barText(t0), '15:04');
    });

    test('ISO weeks', () {
      expect(MonthView.weekOf(DateTime(2026, 1, 1)), 1);
      expect(MonthView.weekOf(DateTime(2027, 1, 1)), 53);
      expect(MonthView.weekOf(DateTime(2024, 12, 30)), 1);
    });

    for (final first in [1, 6, 7]) {
      testWidgets('calendar, week from day $first', (t) async {
        await t.runAsync(() async {});
        await show(t, SizedBox(width: 260, child: MonthView(month: DateTime(2026, 2), today: t0, firstDay: first, locale: 'en_US', weekNumbers: true, onPick: (_) {}, onGo: (_) {})));
        // Every day once, under its own weekday.
        final x = t.getCenter(find.text('11').first).dx; // 11 Feb 2026 is a Wednesday
        final heads = find.text('W');
        expect(t.getCenter(heads).dx, closeTo(x, 1));
        expect(find.text('28'), findsWidgets);
      });
    }
  });

  testWidgets('input sources: pick one', (t) async {
    final all = offlineApplets(dir);
    all.keyboard.addSource(const InputSource('bg', name: 'Bulgarian'));
    var closed = false;
    await show(t, Builder(builder: (context) => all.input.buildPanel(context, () => closed = true)));
    await t.tap(find.text('Bulgarian'));
    expect((all.keyboard.active.layout, closed), ('bg', true));
    await t.pumpWidget(const SizedBox());
    await t.runAsync(all.dispose);
  });

  testWidgets('settings: appearance, order, visibility', (t) async {
    final all = offlineApplets(dir);
    t.view
      ..physicalSize = const Size(900, 1400)
      ..devicePixelRatio = 1;
    addTearDown(t.view.reset);
    for (final p in AppletSettings.pages.keys) {
      await show(t, SizedBox(width: 560, child: SingleChildScrollView(child: AppletSettings(page: p, applets: all, openSheet: (_) {}, closeSheet: () {}))));
      await t.pump();
      expect(t.takeException(), isNull, reason: p);
    }
    expect(find.text('NetworkManager is not running.'), findsOneWidget);
    await t.tap(find.byType(KlaraSwitch).first);
    expect(all.appearance.glass.value.dark, isTrue);
    final first = all.host.applets.first.id;
    await t.tap(find.text('↓').first);
    expect(all.host.applets[1].id, first);
    all.host.flush();
    expect((jsonDecode(file.readAsStringSync()) as Map)['applets']['appearance']['dark'], isTrue);
    await t.pumpWidget(const SizedBox());
    await t.runAsync(all.dispose);
  });

  testWidgets('media keys are ours even with nothing to control', (t) async {
    final all = offlineApplets(dir);
    KeyEvent e(LogicalKeyboardKey k) => KeyDownEvent(physicalKey: PhysicalKeyboardKey.audioVolumeUp, logicalKey: k, timeStamp: Duration.zero);
    expect(all.handleKey(e(LogicalKeyboardKey.audioVolumeUp)), isTrue);
    expect(all.handleKey(e(LogicalKeyboardKey.audioVolumeMute)), isTrue);
    expect(all.handleKey(e(LogicalKeyboardKey.keyA)), isFalse);
    await t.runAsync(all.dispose);
  });
}
