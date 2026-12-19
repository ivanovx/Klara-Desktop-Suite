import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:klara_applets/klara_applets.dart';
import 'package:klara_session/klara_session.dart';
import 'package:klara_ui/klara_ui.dart';
import 'package:klara_wayland/klara_wayland.dart';

import 'login_view.dart';

/// The login screen: Sora as greetd's greeter (`KLARA_GREETER=1`). It runs
/// as greetd's own unprivileged user, without any desktop behind it.
class GreeterApp extends StatefulWidget {
  const GreeterApp({super.key, this.accounts, this.greetd, this.onDone});

  /// Overrides for tests.
  final List<Account>? accounts;
  final GreetdClient? greetd;
  final VoidCallback? onDone;

  @override
  State<GreeterApp> createState() => _GreeterAppState();
}

class _GreeterAppState extends State<GreeterApp> {
  late final GreetdClient? _greetd = widget.greetd ?? GreetdClient.fromEnvironment();
  late final List<Account> _accounts = widget.accounts ?? accountsFromPasswd(_read('/etc/passwd'));
  late final int _last = _accounts.indexWhere((a) => a.userName == _read(_lastFile).trim());

  static const _shell = MethodChannel('klara/shell', JSONMethodCodec());

  /// The layouts the computer was installed with; nobody's own are known yet.
  late final KeyboardService _keyboard = KeyboardService(
    configure: ({required layouts, required variants, required options, required rate, required delay}) =>
        WaylandShell.sendKeyboard(_shell, layouts: layouts, variants: variants, options: options, rate: rate, delay: delay),
    select: (g) async {
      await _shell.invokeMethod<Object?>('keyboardGroup', {'group': g}).catchError((Object _) => null);
    },
  );

  @override
  void initState() {
    super.initState();
    _shell.setMethodCallHandler((c) async {
      if (c.method == 'keyboardGroup') _keyboard.groupChanged(((c.arguments as Map)['group'] as num).toInt());
      return null;
    });
    _keyboard.catalog();
  }

  @override
  void dispose() {
    _shell.setMethodCallHandler(null);
    _keyboard.dispose();
    super.dispose();
  }

  static String get _lastFile => '${Platform.environment['XDG_CACHE_HOME'] ?? '${Platform.environment['HOME'] ?? ''}/.cache'}/klara-last-user';

  static String _read(String path) {
    try {
      return File(path).readAsStringSync();
    } catch (_) {
      return '';
    }
  }

  Future<String?> _login(Account a, String password) async {
    try {
      await _greetd!.login(a.userName, password, command: [Platform.environment['KLARA_SESSION'] ?? 'klara-session']);
    } on LoginException catch (e) {
      return e.message;
    }
    try {
      File(_lastFile)
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(a.userName);
    } catch (_) {} // only a convenience
    // greetd starts the session once the greeter (the compositor) is gone.
    (widget.onDone ?? () => _shell.invokeMethod<Object?>('quit'))();
    return null;
  }

  static Future<void> _power(String verb) => Process.run('systemctl', [verb]).then((r) {
        if (r.exitCode != 0) debugPrint('[Greeter] systemctl $verb: ${r.stderr}');
      });

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Klara',
        debugShowCheckedModeBanner: false,
        home: DefaultTextStyle(
          style: KlaraTokens.text,
          child: LoginView(
            accounts: _accounts,
            keyboard: _keyboard,
            initial: _last < 0 ? 0 : _last,
            note: _greetd == null
                ? 'The login service (greetd) is not running.'
                : _accounts.isEmpty
                    ? 'There are no accounts on this computer.'
                    : null,
            onLogin: _login,
            actions: [
              ('Sleep', () => _power('suspend')),
              ('Restart', () => _power('reboot')),
              ('Shut Down', () => _power('poweroff')),
            ],
          ),
        ),
      );
}
