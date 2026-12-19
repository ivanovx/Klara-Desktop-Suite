import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:klara_applets/klara_applets.dart';
import 'package:klara_core/klara_core.dart';
import 'package:klara_pane/klara_pane.dart';
import 'package:klara_ui/klara_ui.dart';

class _Applet extends AppletBase {
  _Applet(this.id);
  @override
  final String id;
  final List<String> log = [];
  @override
  String get name => id.toUpperCase();
  @override
  String? get settingsPage => id;
  @override
  void onOpened() {
    super.onOpened();
    log.add('open');
  }

  @override
  void onClosed() {
    super.onClosed();
    log.add('close');
  }

  @override
  void onScroll(double steps) => log.add('scroll $steps');
  @override
  Widget buildIcon(BuildContext context, AppletStyle style) => Text('i$id', style: style.text);
  final field = TextEditingController();
  @override
  Widget buildContent(BuildContext context, VoidCallback close) => Column(children: [Text('panel $id'), KlaraField(controller: field)]);
}

void main() {
  late Directory dir;
  late AppletHost host;
  late SimulatedShell shell;
  late List<String> settings;

  Future<void> start(WidgetTester t) async {
    dir = Directory.systemTemp.createTempSync('klara_pane_');
    settings = [];
    host = AppletHost([_Applet('a'), _Applet('b'), _Applet('c')], file: File('${dir.path}/applets.json'), onOpenSettings: settings.add);
    shell = SimulatedShell(catalog: const [AppEntry(id: finderAppId, name: 'Finder', iconName: 'x', persistent: true)], pinned: const []);
    await t.pumpWidget(WidgetsApp(
      color: const Color(0xFFFFFFFF),
      pageRouteBuilder: <T>(s, b) => PageRouteBuilder<T>(settings: s, pageBuilder: (c, _, __) => b(c)),
      home: Align(alignment: Alignment.topCenter, child: Pane(controller: shell, applets: host)),
    ));
    await t.pump();
  }

  Future<void> stop(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    host.dispose();
    shell.dispose();
    dir.deleteSync(recursive: true);
  }

  _Applet applet(String id) => host.byId(id)! as _Applet;
  List<String> bar(WidgetTester t) => (['a', 'b', 'c'].where((x) => find.text('i$x').evaluate().isNotEmpty).toList()..sort((x, y) => t.getCenter(find.text('i$x')).dx.compareTo(t.getCenter(find.text('i$y')).dx)));

  testWidgets('press opens, hover and arrows go on, Esc closes; the shell has the keyboard meanwhile', (t) async {
    await start(t);
    await t.tap(find.text('ia'));
    await t.pumpAndSettle();
    expect(find.text('panel a'), findsOneWidget);
    expect(shell.shellTakesKeyboard, isTrue);
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(t.getCenter(find.text('ib')));
    await t.pumpAndSettle();
    expect(find.text('panel a'), findsNothing);
    expect(find.text('panel b'), findsOneWidget);
    expect(applet('a').log, ['open', 'close']);
    expect(shell.shellTakesKeyboard, isTrue);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pumpAndSettle();
    expect(find.text('panel c'), findsOneWidget);
    // In a field the arrows move the cursor.
    await t.tap(find.byType(EditableText));
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await t.pumpAndSettle();
    expect(find.text('panel c'), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(find.text('panel c'), findsNothing);
    expect(shell.shellTakesKeyboard, isFalse);
    expect(applet('c').log, ['open', 'close']);
    await stop(t);
  });

  testWidgets('wheel, right click to hide, settings, opening from elsewhere', (t) async {
    await start(t);
    await t.sendEventToBinding(PointerScrollEvent(position: t.getCenter(find.text('ib')), scrollDelta: const Offset(0, -20)));
    expect(applet('b').log, ['scroll 1.0']);
    await t.tap(find.text('ib'), buttons: kSecondaryButton);
    await t.pumpAndSettle();
    await t.tap(find.text('Hide from Menu Bar'));
    await t.pumpAndSettle();
    expect(bar(t), ['a', 'c']);
    // It can still ask something.
    host.openPanel('b');
    await t.pumpAndSettle();
    expect(find.text('panel b'), findsOneWidget);
    await t.tap(find.text('B Settings…'));
    await t.pumpAndSettle();
    expect(settings, ['b']);
    expect(find.text('panel b'), findsNothing);
    await stop(t);
  });

  testWidgets('⌘‑drag moves an applet, or takes it off the bar', (t) async {
    await start(t);
    await t.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    Future<void> drag(String id, Offset to) async {
      final g = await t.startGesture(t.getCenter(find.text('i$id')));
      await g.moveTo(to);
      await t.pump();
      await g.up();
      await t.pump();
    }

    await drag('a', t.getCenter(find.text('ic')) + const Offset(20, 0));
    expect(bar(t), ['b', 'c', 'a']);
    await drag('a', t.getCenter(find.text('ib')) - const Offset(5, 0));
    expect(bar(t), ['a', 'b', 'c']);
    await drag('b', const Offset(300, 300));
    expect(bar(t), ['a', 'c']);
    expect(find.textContaining('panel'), findsNothing);
    await t.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await stop(t);
  });
}
