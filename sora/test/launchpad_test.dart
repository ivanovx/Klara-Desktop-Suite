import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:klara_core/klara_core.dart';
import 'package:klara_pod/klara_pod.dart';
import 'package:klara_pod/testing.dart';
import 'package:klara_ui/klara_ui.dart';
import 'package:sora/src/launchpad.dart';

class _Shell extends SimulatedShell {
  _Shell()
      : super(catalog: const [
          AppEntry(id: finderAppId, name: 'Finder', iconName: 'x', persistent: true),
          AppEntry(id: launcherAppId, name: 'Launchpad', iconName: 'x'),
          AppEntry(id: 'mail', name: 'Mail', iconName: 'x'),
        ], pinned: const [finderAppId, launcherAppId]);
}

void main() {
  // Real sockets do not progress inside a widget test's fake time.
  Future<void> real(WidgetTester t, bool Function() ok) => t.runAsync(() => eventually(ok));

  testWidgets('indexes installed AppImages, installs, searches, launches', (t) async {
    final shell = _Shell();
    late FakeAppd appd;
    late PodService pods;
    final uninstall = <String>[];
    await t.runAsync(() async {
      appd = await FakeAppd.start();
      appd.apps = [
        {'package_id': 'krita', 'name': 'Krita', 'file_path': '/a/k.AppImage', 'categories': ['Graphics']},
      ];
      pods = PodService(socket: appd.socket);
      await eventually(() => pods.available);
    });
    await t.pumpWidget(Directionality(
      textDirection: TextDirection.ltr,
      child: MediaQuery(
        data: const MediaQueryData(size: Size(800, 600)),
        child: DefaultTextStyle(
          style: KlaraTokens.text,
          child: Overlay(initialEntries: [
            OverlayEntry(
              builder: (_) => Launchpad(
                  shell: shell, pods: pods, onUninstall: (a) => uninstall.add(a.packageId), onShowInFinder: (_) {}),
            ),
          ]),
        ),
      ),
    ));
    expect(find.text('Krita'), findsNothing);

    shell.dockActivate(launcherAppId);
    await t.pumpAndSettle();
    expect(find.text('Krita'), findsOneWidget);
    expect(find.text('Mail'), findsOneWidget);
    expect(find.text('Launchpad'), findsNothing);

    // A new install appears by itself: progress first, then the app.
    appd.publish('app.installing', {'package_id': 'b', 'name': 'Blender', 'done': 1, 'total': 2});
    await real(t, () => pods.installs.isNotEmpty);
    await t.pump();
    expect(find.text('Installing…'), findsOneWidget);
    appd.publish('catalog.app_registered', {'package_id': 'b', 'name': 'Blender', 'file_path': '/a/b.AppImage'});
    appd.publish('app.install_finished', {'package_id': 'b', 'ok': true});
    await real(t, () => pods.installs.isEmpty);
    await t.pump();
    expect(find.text('Blender'), findsOneWidget);

    // Wiggle mode: only AppImages get an ✕.
    await t.longPress(find.text('Krita'));
    await t.pump();
    final cross = find.byWidgetPredicate((w) => w is CustomPaint && '${w.painter.runtimeType}' == '_CrossPainter');
    expect(cross, findsNWidgets(2));
    await t.tap(cross.first);
    await t.pump();
    expect(uninstall, ['b']);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(shell.launchpadOpen, isTrue);

    // Search by category, Return launches it.
    await t.enterText(find.byType(EditableText), 'graph');
    await t.pump();
    expect(find.text('Krita'), findsOneWidget);
    expect(find.text('Mail'), findsNothing);
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pumpAndSettle();
    expect(shell.launchpadOpen, isFalse);
    await real(t, () => appd.requests.isNotEmpty);
    expect(appd.requests.single.$1, 'app.launch');
    expect(appd.requests.single.$2['package_id'], 'krita');

    pods.dispose();
    await t.runAsync(appd.close);
    shell.dispose();
  }, skip: !Platform.isLinux);

  test('search ranks prefixes first', () {
    LaunchpadItem i(String n) => LaunchpadItem(id: n, name: n, icon: '');
    expect([for (final x in launchpadSearch([i('Photo Maker'), i('Remake'), i('Make')], 'mak')) x.name], ['Make', 'Photo Maker', 'Remake']);
  });
}
