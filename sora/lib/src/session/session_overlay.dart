import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:klara_applets/klara_applets.dart';
import 'package:klara_session/klara_session.dart';
import 'package:klara_ui/klara_ui.dart';

import 'login_view.dart';
import 'session_controller.dart';

/// Puts the session's dialogs and the lock screen above everything in
/// [child], menus and drag images included, and keeps the keyboard there.
class SessionOverlay extends StatelessWidget {
  const SessionOverlay({super.key, required this.controller, this.keyboard, required this.child});

  final KeyboardService? keyboard;

  final SessionController controller;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      child: child,
      builder: (context, child) {
        final auth = controller.service.authRequests.firstOrNull;
        final dialog = controller.dialog;
        final Widget? top = controller.locked
            ? LoginView(
                key: const ValueKey('lock'),
                accounts: [?controller.service.account],
                keyboard: keyboard,
                onLogin: (_, password) => controller.unlock(password),
              )
            : dialog != null
                ? _Modal(child: _DialogPanel(key: ObjectKey(dialog), controller: controller, dialog: dialog))
                : auth != null
                    ? _Modal(child: _AuthPanel(key: ValueKey(auth.id), service: controller.service, request: auth))
                    : null;
        return Stack(fit: StackFit.expand, children: [
          ExcludeFocus(excluding: top != null, child: child!),
          if (top != null)
            // Text fields want an Overlay; this one is above the app's.
            FocusScope(autofocus: true, child: Overlay.wrap(child: top)),
        ]);
      },
    );
  }
}

class _Modal extends StatelessWidget {
  const _Modal({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => ColoredBox(color: const Color(0x33000000), child: Center(child: child));
}

class _DialogPanel extends StatefulWidget {
  const _DialogPanel({super.key, required this.controller, required this.dialog});

  final SessionController controller;
  final SessionDialog dialog;

  @override
  State<_DialogPanel> createState() => _DialogPanelState();
}

class _DialogPanelState extends State<_DialogPanel> {
  int _left = 60;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    if (widget.dialog.leave != null) {
      _timer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (--_left <= 0) {
          widget.dialog.answer(widget.dialog.buttons.length - 1);
        } else {
          setState(() {});
        }
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final d = widget.dialog;
    final last = d.buttons.length - 1;
    final what = switch (d.leave) {
      Leave.logout => 'You will be logged out automatically in',
      Leave.restart => 'The computer will restart automatically in',
      Leave.shutdown => 'The computer will shut down automatically in',
      null => null,
    };
    return KlaraSheet(
      title: d.title,
      message: what == null ? d.message : '$what $_left ${_left == 1 ? 'second' : 'seconds'}.',
      onCancel: () => d.answer(0),
      onSubmit: () => d.answer(last),
      buttons: [for (final (i, b) in d.buttons.indexed) KlaraButton(b, primary: i == last, onTap: () => d.answer(i))],
      child: d.leave == null
          ? null
          : Align(
              alignment: Alignment.centerLeft,
              child: KlaraCheck(
                value: widget.controller.reopen,
                label: 'Reopen windows when logging back in',
                onChanged: (v) => widget.controller.setPrefs(reopen: v),
              ),
            ),
    );
  }
}

/// "Klara wants to make changes": polkit's question.
class _AuthPanel extends StatefulWidget {
  const _AuthPanel({super.key, required this.service, required this.request});

  final SessionService service;
  final AuthRequest request;

  @override
  State<_AuthPanel> createState() => _AuthPanelState();
}

class _AuthPanelState extends State<_AuthPanel> {
  final TextEditingController _password = TextEditingController();
  final FocusNode _focus = FocusNode();
  bool _busy = false;
  int _wrong = 0;
  String? _error;

  Future<void> _submit() async {
    if (_busy) return;
    setState(() => _busy = true);
    String? error;
    try {
      await widget.service.answerAuth(widget.request, _password.text);
    } on BusException catch (e) {
      error = e.message;
    }
    if (!mounted) return; // answered: the panel is gone
    _password.clear();
    setState(() {
      _busy = false;
      _error = error;
      if (error != null) _wrong++;
    });
    _focus.requestFocus();
  }

  void _cancel() => widget.service.cancelAuth(widget.request).catchError((Object _) {});

  @override
  void dispose() {
    _password.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final r = widget.request;
    return Shake(
      times: _wrong,
      child: KlaraSheet(
        leading: const AppIcon(iconName: 'system-lock-screen', size: 52, fallback: 'org.gnome.Settings'),
        title: r.message.isEmpty ? 'The system wants to make changes.' : r.message,
        message: 'Enter the password for “${r.realName}” to allow this.',
        hasFields: true,
        onCancel: _cancel,
        onSubmit: _submit,
        buttons: [KlaraButton('Cancel', onTap: _cancel), KlaraButton('Allow', primary: true, onTap: _busy ? null : _submit)],
        child: Column(children: [
          KlaraField(controller: _password, focusNode: _focus, placeholder: 'Password', obscure: true, autofocus: true, enabled: !_busy),
          if (_error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_error!, style: uiText(size: 11.5, color: const Color(0xFFD70015)))),
        ]),
      ),
    );
  }
}
