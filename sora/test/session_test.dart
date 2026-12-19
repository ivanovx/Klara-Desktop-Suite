import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:klara_applets/testing.dart';
import 'package:klara_core/klara_core.dart';
import 'package:klara_finder/klara_finder.dart';
import 'package:klara_pod/testing.dart';
import 'package:klara_session/klara_session.dart';
import 'package:klara_ui/klara_ui.dart';
import 'package:sora/src/session/login_view.dart';
import 'package:sora/src/session/session_controller.dart';
import 'package:sora/src/session/session_overlay.dart';
import 'package:sora/src/session/settings_view.dart';

/// An app that stays open when asked to quit (unsaved work).
class _Shell extends SimulatedShell {
  _Shell()
      : super(launchDelay: Duration.zero, catalog: const [
          AppEntry(id: finderAppId, name: 'Finder', iconName: 'x', persistent: true),
          AppEntry(id: 'mail', name: 'Mail', iconName: 'x'),
          AppEntry(id: 'stubborn', name: 'Stubborn', iconName: 'x'),
        ], pinned: const []);

  @override
  void quit(String appId) {
    if (appId != 'stubborn') super.quit(appId);
  }
}

void main() {
  late Directory root;
  late FakeAppd bus;
  late SessionService service;
  late _Shell shell;
  late FinderService finder;
  late SessionController session;
  var ended = 0;

  Future<void> start(WidgetTester t, {bool serviceRuns = true}) async {
    ended = 0;
    root = Directory.systemTemp.createTempSync('klara_sora_');
    final home = root.path;
    await t.runAsync(() async {
      bus = await FakeAppd.start();
      bus.onRequest = (topic, p) => switch (topic) {
            'session.info' => {
                'account': {'user_name': 'ivan', 'real_name': 'Иван Петров', 'me': true, 'admin': true},
                'can': {'restart': true, 'shutdown': false},
              },
            'account.list' => {
                'can_edit': true,
                'accounts': [
                  {'user_name': 'ivan', 'real_name': 'Иван Петров', 'me': true, 'admin': true},
                  {'user_name': 'ana', 'real_name': 'Ana'},
                ],
              },
            'session.unlock' when p['password'] != 'right' => throw const BusException('wrong_password', 'The password is wrong.'),
            'session.auth_respond' when p['password'] == 'no' => throw const BusException('wrong_password', 'The password is wrong.'),
            'account.create' when p['user_name'] == 'ana' => throw const BusException('exists', 'An account “ana” already exists.'),
            _ => const <String, Object?>{},
          };
      service = SessionService(socket: serviceRuns ? bus.socket : '${root.path}/none');
      if (serviceRuns) await eventually(() => service.available);
    });
    shell = _Shell();
    final env = {'HOME': home, 'XDG_CONFIG_HOME': '$home/cfg', 'XDG_DATA_DIRS': '$home/none'};
    finder = FinderService(shell: shell, files: LocalFileProvider(home: home, environment: env), ops: FileOps(trashDir: '$home/Trash'), apps: DesktopApps(environment: env));
    session = SessionController(
        shell: shell, finder: finder, service: service, endSession: () => ended++, stateDir: Directory('$home/state'), patience: const Duration(milliseconds: 200));
  }

  Future<void> stop(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    session.dispose();
    service.dispose();
    finder.dispose();
    shell.dispose();
    await t.runAsync(bus.close);
    root.deleteSync(recursive: true);
  }

  Future<void> show(WidgetTester t, Widget child) async {
    t.view.physicalSize = const Size(1280, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(WidgetsApp(
      color: const Color(0xFF000000),
      builder: (_, c) => DefaultTextStyle(style: KlaraTokens.text, child: SessionOverlay(controller: session, child: c!)),
      onGenerateRoute: (_) => PageRouteBuilder<void>(pageBuilder: (_, _, _) => child),
    ));
    await t.pump();
  }

  /// Lets real sockets and timers run, then draws.
  Future<void> real(WidgetTester t, bool Function() ok) async {
    for (var i = 0; i < 300 && !ok(); i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await t.pump();
    }
    expect(ok(), isTrue, reason: 'never happened');
    await t.pump();
  }

  bool asked(String topic) => bus.requests.any((r) => r.$1 == topic);

  testWidgets('lock: covers everything, only the password opens it', (t) async {
    await start(t);
    final below = TextEditingController();
    final belowFocus = FocusNode();
    await show(t, Center(child: EditableText(controller: below, focusNode: belowFocus, style: KlaraTokens.text, cursorColor: const Color(0xFF000000), backgroundCursorColor: const Color(0xFF000000), autofocus: true)));
    expect(belowFocus.hasFocus, isTrue);
    session.lock();
    await t.pump();
    await t.pump();
    await real(t, () => asked('session.lock'));
    expect(find.text('Иван Петров'), findsOneWidget);
    expect(shell.shellTakesKeyboard, isTrue);
    expect(belowFocus.hasFocus, isFalse);

    final field = find.descendant(of: find.byType(LoginView), matching: find.byType(EditableText));
    await t.enterText(field, 'wrong');
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await real(t, () => bus.requests.where((r) => r.$1 == 'session.unlock').length == 1);
    await real(t, () => t.widget<EditableText>(field).controller.text.isEmpty);
    await t.pump(const Duration(seconds: 1));
    expect(session.locked, isTrue);
    expect(find.text('The password is wrong.'), findsOneWidget);

    await t.enterText(field, 'right');
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await real(t, () => !session.locked);
    expect(find.byType(LoginView), findsNothing);
    expect(shell.shellTakesKeyboard, isFalse);
    expect(below.text, isEmpty);
    await stop(t);
  });

  testWidgets('without sessiond nobody gets locked out', (t) async {
    await start(t, serviceRuns: false);
    await show(t, const SizedBox());
    session.lock();
    await t.pump();
    expect(session.locked, isFalse);
    expect(find.text('The screen can’t be locked.'), findsOneWidget);
    await t.tap(find.text('OK'));
    await t.pump();
    await stop(t);
  });

  testWidgets('a lost sessiond does not unlock', (t) async {
    await start(t);
    await show(t, const SizedBox());
    session.lock();
    await t.pump();
    bus.dropConnections();
    await real(t, () => !service.available);
    expect(session.locked, isTrue);
    expect(find.byType(LoginView), findsOneWidget);
    await stop(t);
  });

  testWidgets('log out closes apps, remembers them and ends the session', (t) async {
    await start(t);
    await show(t, const SizedBox());
    shell.launch('mail');
    await t.pump(const Duration(milliseconds: 1));
    final leaving = session.leave(Leave.logout);
    await t.pump();
    expect(find.textContaining('automatically in 60 seconds'), findsOneWidget);
    await t.pump(const Duration(seconds: 1));
    expect(find.textContaining('59 seconds'), findsOneWidget);
    await t.tap(find.text('Log Out'));
    await t.pump();
    await leaving;
    expect(ended, 1);
    expect(shell.runningApps.containsKey('mail'), isFalse);
    // The next session opens Mail again, once.
    await session.restore();
    await t.pump(const Duration(milliseconds: 1));
    expect(shell.runningApps.containsKey('mail'), isTrue);
    shell.quit('mail');
    await session.restore();
    expect(shell.runningApps.containsKey('mail'), isFalse);
    await stop(t);
  });

  testWidgets('an app with unsaved work can stop the log out; Esc cancels', (t) async {
    await start(t);
    await show(t, const SizedBox());
    shell.launch('stubborn');
    await t.pump(const Duration(milliseconds: 1));
    final leaving = session.leave(Leave.logout);
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    for (var i = 0; i < 10 && find.textContaining('is still open').evaluate().isEmpty; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
      await t.pump(const Duration(milliseconds: 60));
    }
    expect(find.text('“Stubborn” is still open.'), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pump();
    await leaving;
    expect(ended, 0);
    expect(shell.runningApps.containsKey('stubborn'), isTrue);
    expect(session.dialog, isNull);
    await stop(t);
  });

  testWidgets('restart goes through logind; shut down is refused where it is impossible', (t) async {
    await start(t);
    await show(t, const SizedBox());
    var left = false;
    session.leave(Leave.restart).then((_) => left = true);
    await t.pump();
    await t.tap(find.text('Restart'));
    await t.pump();
    await real(t, () => asked('session.power'));
    expect(bus.requests.last.$2, {'action': 'restart'});
    await real(t, () => left);
    expect(ended, 0, reason: 'systemd ends the session');
    session.leave(Leave.shutdown);
    await t.pump();
    expect(find.text('The computer can’t shut down from here.'), findsOneWidget);
    await t.tap(find.text('OK'));
    await t.pump(const Duration(milliseconds: 1)); // df of the Finder window
    await stop(t);
  });

  testWidgets('polkit asks for the password', (t) async {
    await start(t);
    await show(t, const SizedBox());
    bus.publish('session.auth_requested', {'id': '7', 'message': 'Add a user', 'user': 'ivan', 'real_name': 'Иван Петров'});
    await real(t, () => service.authRequests.isNotEmpty);
    await t.pump();
    expect(find.text('Add a user'), findsOneWidget);
    await t.enterText(find.byType(EditableText), 'no');
    await t.tap(find.text('Allow'));
    await real(t, () => asked('session.auth_respond'));
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    await t.pump(const Duration(seconds: 1));
    expect(find.text('The password is wrong.'), findsOneWidget);
    await t.tap(find.text('Cancel'));
    await real(t, () => bus.requests.last.$2['cancel'] == true);
    bus.publish('session.auth_finished', {'id': '7'});
    await real(t, () => service.authRequests.isEmpty);
    await t.pump();
    expect(find.text('Add a user'), findsNothing);
    await stop(t);
  });

  testWidgets('settings: add an account, errors stay in the sheet', (t) async {
    await start(t);
    final id = shell.openWindow(settingsAppId, title: 'System Settings');
    settingsPage.value = 'account';
    final applets = offlineApplets(Directory('${root.path}/applets'));
    addTearDown(applets.dispose);
    await show(t, SettingsView(controller: session, applets: applets, window: shell.windows.firstWhere((w) => w.id == id)));
    await t.tap(find.text('Users & Groups'));
    await t.pump();
    expect(find.text('Ana'), findsOneWidget);
    await t.tap(find.text('Add Account…'));
    await t.pumpAndSettle();
    final fields = find.byType(EditableText);
    expect(fields, findsNWidgets(4));
    await t.enterText(fields.at(0), 'Ана');
    expect(t.widget<EditableText>(fields.at(1)).controller.text, 'ana');
    await t.enterText(fields.at(2), 'secret');
    await t.enterText(fields.at(3), 'other');
    await t.tap(find.text('Create Account'));
    await t.pump();
    expect(find.text('The passwords are not the same.'), findsOneWidget);
    await t.enterText(fields.at(3), 'secret');
    await t.tap(find.text('Create Account'));
    await real(t, () => asked('account.create'));
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    await t.pump();
    expect(find.textContaining('already exists'), findsOneWidget);
    await t.enterText(fields.at(1), 'ana2');
    await t.tap(find.text('Create Account'));
    await real(t, () => bus.requests.where((r) => r.$1 == 'account.create').length == 2);
    expect(bus.requests.last.$2, {'user_name': 'ana2', 'real_name': 'Ана', 'password': 'secret', 'admin': false});
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    await t.pumpAndSettle();
    expect(find.text('Create Account'), findsNothing);
    await stop(t);
  });

  testWidgets('login screen: choose a person, type, log in', (t) async {
    final tries = <(String, String)>[];
    t.view.physicalSize = const Size(1280, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(WidgetsApp(
      color: const Color(0xFF000000),
      onGenerateRoute: (_) => PageRouteBuilder<void>(
        pageBuilder: (_, _, _) => LoginView(
          accounts: const [Account(userName: 'ana', realName: 'Ana'), Account(userName: 'bo', realName: 'Bo')],
          onLogin: (a, p) async {
            tries.add((a.userName, p));
            return p == 'right' ? null : 'The password is wrong.';
          },
        ),
      ),
    ));
    await t.pump();
    await t.tap(find.text('Bo'));
    await t.pump();
    await t.enterText(find.byType(EditableText), 'x');
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    expect(find.text('The password is wrong.'), findsOneWidget);
    await t.enterText(find.byType(EditableText), 'right');
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pump();
    expect(tries, [('bo', 'x'), ('bo', 'right')]);
    await t.pumpWidget(const SizedBox());
  });

  test('clock text', () => expect(LockClock.textFor(DateTime(2026, 12, 18, 9, 5)), ('Friday, 18 December', '9:05')));
}
