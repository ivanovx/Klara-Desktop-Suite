import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:klara_applets/klara_applets.dart';
import 'package:klara_core/klara_core.dart';
import 'package:klara_session/klara_session.dart';
import 'package:klara_ui/klara_ui.dart';

import 'session_controller.dart';
import 'wallpaper_page.dart';
import 'widgets.dart';

const _muted = Color(0x8C000000);
const _red = Color(0xFFD70015);

/// The page System Settings shows: 'account', 'people', 'lock', 'wallpaper' or one of
/// [AppletSettings.pages]. Set from outside to open it there.
final ValueNotifier<String> settingsPage = ValueNotifier('account');

/// System Settings: my account, all accounts, the lock screen, the applets.
class SettingsView extends StatefulWidget {
  const SettingsView({super.key, required this.controller, required this.applets, required this.window, this.focused = true});

  final SessionController controller;
  final KlaraApplets applets;
  final ShellWindow window;
  final bool focused;

  @override
  State<SettingsView> createState() => _SettingsViewState();
}

class _SettingsViewState extends State<SettingsView> {
  String get _page => settingsPage.value;

  /// The sheet over the window, built by whoever opened it.
  Widget? _sheet;

  SessionService get _service => widget.controller.service;

  void _open(Widget sheet) => setState(() => _sheet = sheet);
  void _close() {
    if (mounted) setState(() => _sheet = null);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([widget.controller, _service, settingsPage]),
      builder: (context, _) {
        final me = _service.account;
        return Stack(children: [
          Positioned.fill(
            child: ColoredBox(
              color: const Color(0xFFF5F5F7),
              child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Container(
                  width: 200,
                  padding: const EdgeInsets.fromLTRB(10, 46, 10, 10),
                  decoration: const BoxDecoration(color: Color(0xFFEAEAEE), border: Border(right: BorderSide(color: Color(0x1A000000)))),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    if (me != null)
                      _side(
                        'account',
                        Row(children: [
                          AvatarView(account: me, size: 36),
                          const SizedBox(width: 9),
                          Expanded(
                            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                              Text(me.realName, maxLines: 1, overflow: TextOverflow.ellipsis, style: uiText(weight: FontWeight.w600)),
                              Text('My Account', style: uiText(size: 11, color: _muted)),
                            ]),
                          ),
                        ]),
                        tall: true,
                      ),
                    const SizedBox(height: 8),
                    _side('people', Text('Users & Groups', style: uiText())),
                    _side('lock', Text('Lock Screen', style: uiText())),
                    _side('wallpaper', Text('Wallpaper', style: uiText())),
                    const SizedBox(height: 10),
                    for (final e in AppletSettings.pages.entries) _side(e.key, Text(e.value, style: uiText())),
                  ]),
                ),
                Expanded(
                  child: !_service.available && (_page == 'account' || _page == 'people')
                      ? Center(child: Text('The session service is not running.', style: uiText(color: _muted)))
                      : SingleChildScrollView(
                          key: ValueKey(_page),
                          padding: const EdgeInsets.fromLTRB(22, 40, 22, 22),
                          child: switch (_page) {
                            'account' => _mine(me),
                            'people' => _people(),
                            'lock' => _lock(),
                            'wallpaper' => const WallpaperPage(),
                            final p => AppletSettings(page: p, applets: widget.applets, openSheet: _open, closeSheet: _close),
                          },
                        ),
                ),
              ]),
            ),
          ),
          // The window has no title bar: its empty top edge moves it.
          Positioned(top: 0, left: 0, right: 0, height: 38, child: WindowDragArea(shell: widget.controller.shell, window: widget.window, child: const SizedBox.expand())),
          Positioned(left: 18, top: 18, child: TrafficLights(focused: widget.focused, shell: widget.controller.shell, window: widget.window)),
          if (_sheet != null)
            Positioned.fill(
              child: ColoredBox(
                color: const Color(0x33000000),
                child: FocusScope(autofocus: true, child: Center(child: SingleChildScrollView(child: _sheet))),
              ),
            ),
        ]);
      },
    );
  }

  Widget _side(String page, Widget child, {bool tall = false}) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => settingsPage.value = page,
        child: Container(
          padding: EdgeInsets.symmetric(horizontal: 9, vertical: tall ? 7 : 6),
          margin: const EdgeInsets.only(bottom: 2),
          decoration: BoxDecoration(color: Color(_page == page ? 0x1F000000 : 0x00000000), borderRadius: BorderRadius.circular(7)),
          child: child,
        ),
      );

  Widget _title(String s) => SettingsTitle(s);
  Widget _group(List<Widget> rows) => SettingsGroup(children: rows);
  Widget _row(String label, Widget trailing, {String? hint}) => SettingsRow(label, trailing, hint: hint);

  Widget _note() => Text(
        'Names, passwords and accounts can be changed once the “accountsservice” package is installed.',
        style: uiText(size: 11.5, color: _muted),
      );

  // ── pages ────────────────────────────────────────────────────────────────

  Widget _mine(Account? me) {
    if (me == null) return const SizedBox.shrink();
    final edit = _service.canEditAccounts;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Center(
        child: Column(children: [
          GestureDetector(onTap: () => _picture(me), child: AvatarView(account: me, size: 88)),
          const SizedBox(height: 10),
          Text(me.realName, style: uiText(size: 18, weight: FontWeight.w700)),
          Text('${me.userName} · ${me.admin ? 'Administrator' : 'Standard'}', style: uiText(size: 12, color: _muted)),
          const SizedBox(height: 18),
        ]),
      ),
      _group([
        _row('Picture', KlaraButton('Choose…', onTap: () => _picture(me))),
        _row('Name', KlaraButton('Change…', onTap: edit ? () => _rename(me) : null)),
        _row('Password', KlaraButton('Change…', onTap: edit ? () => _password(me) : null)),
      ]),
      _group([
        _row('Log out of this account', KlaraButton('Log Out…', onTap: () => widget.controller.leave(Leave.logout))),
      ]),
      if (!edit) _note(),
    ]);
  }

  Widget _people() {
    final edit = _service.canEditAccounts;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      _title('Users & Groups'),
      _group([
        for (final a in _service.accounts)
          Row(children: [
            AvatarView(account: a, size: 34),
            const SizedBox(width: 10),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(a.realName, style: uiText(weight: FontWeight.w500)),
                Text(
                  [a.admin ? 'Administrator' : 'Standard', if (a.me) 'you' else if (a.loggedIn) 'logged in'].join(' · '),
                  style: uiText(size: 11, color: _muted),
                ),
              ]),
            ),
            KlaraButton('Options…', onTap: edit ? () => _options(a) : null),
          ]),
      ]),
      Align(alignment: Alignment.centerRight, child: KlaraButton('Add Account…', onTap: edit ? _add : null)),
      if (!edit) Padding(padding: const EdgeInsets.only(top: 14), child: _note()),
    ]);
  }

  Widget _lock() {
    final c = widget.controller;
    const choices = [1, 2, 5, 10, 20, 30, 60, 0];
    String label(int m) => m == 0 ? 'Never' : (m == 60 ? '1 hour' : '$m ${m == 1 ? 'minute' : 'minutes'}');
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      _title('Lock Screen'),
      _group([
        _row(
          'Lock the screen when inactive',
          Builder(
            builder: (context) => KlaraButton('After ${label(c.lockAfter)}'.replaceFirst('After Never', 'Never'), onTap: () async {
              final box = context.findRenderObject()! as RenderBox;
              final pick = await showGlassMenu(context: context, anchor: box.localToGlobal(Offset(0, box.size.height + 4)), items: [
                for (final m in choices) MenuAction('$m', label(m), checked: m == c.lockAfter),
              ]).result;
              if (pick != null) c.setPrefs(lockAfter: int.parse(pick.id));
            }),
          ),
          hint: 'The screen always locks before the computer sleeps.',
        ),
        _row('Lock now', KlaraButton('Lock Screen', onTap: _service.available ? c.lock : null)),
      ]),
      _group([
        _row('Reopen windows when logging back in', KlaraSwitch(value: c.reopen, onChanged: (v) => c.setPrefs(reopen: v))),
      ]),
    ]);
  }

  // ── sheets ───────────────────────────────────────────────────────────────

  void _rename(Account a) => _open(_FormSheet(
        title: 'Change the name of “${a.realName}”',
        fields: [_Field('Full name', initial: a.realName)],
        button: 'Change',
        onCancel: _close,
        onSubmit: (v, _) async {
          await _service.updateAccount(a.userName, realName: v[0]);
          _close();
        },
      ));

  void _password(Account a) => _open(_FormSheet(
        title: a.me ? 'Change your password' : 'Reset the password of “${a.realName}”',
        message: a.me ? null : 'This person will need the new password to log in.',
        fields: [
          if (a.me) const _Field('Old password', secret: true),
          const _Field('New password', secret: true),
          const _Field('Verify', secret: true),
        ],
        button: 'Change',
        validate: (v) => v.last != v[v.length - 2] ? 'The passwords are not the same.' : null,
        onCancel: _close,
        onSubmit: (v, _) async {
          await _service.setPassword(a.userName, old: a.me ? v.first : '', password: v.last);
          _close();
        },
      ));

  void _add() => _open(_FormSheet(
        title: 'New account',
        fields: const [_Field('Full name'), _Field('Account name'), _Field('Password', secret: true), _Field('Verify', secret: true)],
        // The account name follows the full name until it is typed over.
        derive: (v) => {1: suggestUserName(v[0])},
        check: 'Allow this person to administer this computer',
        button: 'Create Account',
        validate: (v) => v[2] != v[3] ? 'The passwords are not the same.' : null,
        onCancel: _close,
        onSubmit: (v, admin) async {
          await _service.createAccount(realName: v[0], userName: v[1], password: v[2], admin: admin);
          _close();
        },
      ));

  void _delete(Account a) => _open(_FormSheet(
        title: 'Delete the account “${a.realName}”?',
        message: 'This person will no longer be able to log in. Their home folder stays unless you choose otherwise.',
        fields: const [],
        check: 'Also delete the home folder (cannot be undone)',
        button: 'Delete Account',
        onCancel: _close,
        onSubmit: (_, files) async {
          await _service.deleteAccount(a.userName, deleteFiles: files);
          _close();
        },
      ));

  void _options(Account a) => _open(_OptionsSheet(
        service: _service,
        userName: a.userName,
        onClose: _close,
        onRename: () => _rename(a),
        onPassword: () => _password(a),
        onPicture: () => _picture(a),
        onDelete: () => _delete(a),
      ));

  void _picture(Account a) => _open(_PictureSheet(
        dirs: [
          for (final p in [Place.pictures, Place.downloads, Place.desktop]) widget.controller.finder.pathOf(p),
        ],
        onCancel: _close,
        onPick: (path) async {
          await _service.updateAccount(a.userName, icon: path);
          _close();
        },
      ));
}

class _Field {
  const _Field(this.label, {this.secret = false, this.initial = ''});

  final String label;
  final bool secret;
  final String initial;
}

/// Labelled fields, an optional check box and the error of the last try.
class _FormSheet extends StatefulWidget {
  const _FormSheet({
    required this.title,
    this.message,
    required this.fields,
    required this.button,
    required this.onSubmit,
    required this.onCancel,
    this.validate,
    this.derive,
    this.check,
  });

  final String title;
  final String? message;
  final List<_Field> fields;
  final String button;
  final String? check;
  final Future<void> Function(List<String> values, bool checked) onSubmit;
  final VoidCallback onCancel;
  final String? Function(List<String> values)? validate;

  /// Values for fields nobody typed into yet, by index.
  final Map<int, String> Function(List<String> values)? derive;

  @override
  State<_FormSheet> createState() => _FormSheetState();
}

class _FormSheetState extends State<_FormSheet> {
  late final List<TextEditingController> _c = [for (final f in widget.fields) TextEditingController(text: f.initial)];
  final Set<int> _typed = {};
  bool _checked = false;
  bool _busy = false;
  String? _error;

  List<String> get _values => [for (final c in _c) c.text];

  @override
  void dispose() {
    for (final c in _c) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    final bad = _values.any((v) => v.isEmpty) ? 'Fill in all fields.' : widget.validate?.call(_values);
    if (bad != null) return setState(() => _error = bad);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.onSubmit(_values, _checked);
    } on BusException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) => KlaraSheet(
        title: widget.title,
        message: widget.message,
        width: 380,
        hasFields: widget.fields.isNotEmpty,
        onCancel: _busy ? null : widget.onCancel,
        onSubmit: _submit,
        buttons: [
          KlaraButton('Cancel', onTap: _busy ? null : widget.onCancel),
          KlaraButton(_busy ? 'Please wait…' : widget.button, primary: true, onTap: _busy ? null : _submit),
        ],
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          for (final (i, f) in widget.fields.indexed)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(children: [
                SizedBox(width: 106, child: Text(f.label, textAlign: TextAlign.right, style: uiText(size: 12))),
                const SizedBox(width: 10),
                Expanded(
                  child: KlaraField(
                    controller: _c[i],
                    obscure: f.secret,
                    autofocus: i == 0,
                    enabled: !_busy,
                    onChanged: (_) {
                      _typed.add(i);
                      widget.derive?.call(_values).forEach((k, v) {
                        if (!_typed.contains(k)) _c[k].text = v;
                      });
                    },
                  ),
                ),
              ]),
            ),
          if (widget.check != null)
            Padding(
              padding: EdgeInsets.only(top: 4, left: widget.fields.isEmpty ? 0 : 116),
              child: KlaraCheck(value: _checked, label: widget.check!, onChanged: (v) => setState(() => _checked = v)),
            ),
          if (_error != null) Padding(padding: const EdgeInsets.only(top: 10), child: Text(_error!, textAlign: TextAlign.center, style: uiText(size: 12, color: _red))),
        ]),
      );
}

class _OptionsSheet extends StatefulWidget {
  const _OptionsSheet({
    required this.service,
    required this.userName,
    required this.onClose,
    required this.onRename,
    required this.onPassword,
    required this.onPicture,
    required this.onDelete,
  });

  final SessionService service;
  final String userName;
  final VoidCallback onClose, onRename, onPassword, onPicture, onDelete;

  @override
  State<_OptionsSheet> createState() => _OptionsSheetState();
}

class _OptionsSheetState extends State<_OptionsSheet> {
  String? _error;
  bool _busy = false;

  Future<void> _set({bool? admin, bool? autoLogin}) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.service.updateAccount(widget.userName, admin: admin, autoLogin: autoLogin);
    } on BusException catch (e) {
      _error = e.message;
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: widget.service,
        builder: (context, _) {
          final a = widget.service.accounts.where((x) => x.userName == widget.userName).firstOrNull;
          if (a == null) return const SizedBox.shrink();
          Widget row(String label, Widget w) => Padding(
                padding: const EdgeInsets.symmetric(vertical: 5),
                child: Row(children: [Expanded(child: Text(label, style: uiText())), w]),
              );
          return KlaraSheet(
            leading: AvatarView(account: a, size: 60),
            title: a.realName,
            message: a.userName,
            width: 380,
            onCancel: widget.onClose,
            onSubmit: widget.onClose,
            buttons: [
              if (!a.me) KlaraButton('Delete Account…', danger: true, onTap: _busy ? null : widget.onDelete),
              KlaraButton('Done', primary: true, onTap: widget.onClose),
            ],
            child: Column(children: [
              row('Name', KlaraButton('Change…', onTap: widget.onRename)),
              row('Picture', KlaraButton('Choose…', onTap: widget.onPicture)),
              row('Password', KlaraButton(a.me ? 'Change…' : 'Reset…', onTap: widget.onPassword)),
              row('Administer this computer', KlaraSwitch(value: a.admin, onChanged: _busy ? null : (v) => _set(admin: v))),
              if (_error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_error!, textAlign: TextAlign.center, style: uiText(size: 12, color: _red))),
            ]),
          );
        },
      );
}

/// Pictures from the usual folders.
class _PictureSheet extends StatefulWidget {
  const _PictureSheet({required this.dirs, required this.onPick, required this.onCancel});

  final List<String> dirs;
  final Future<void> Function(String path) onPick;
  final VoidCallback onCancel;

  @override
  State<_PictureSheet> createState() => _PictureSheetState();
}

class _PictureSheetState extends State<_PictureSheet> {
  List<String>? _files;
  String? _picked;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _scan();
  }

  Future<void> _scan() async {
    final out = <String>[];
    for (final d in widget.dirs) {
      try {
        await for (final e in Directory(d).list()) {
          if (out.length >= 60) break;
          if (e is File && RegExp(r'\.(png|jpe?g|webp)$', caseSensitive: false).hasMatch(e.path) && await e.length() < 8 << 20) out.add(e.path);
        }
      } on FileSystemException {
        continue;
      }
    }
    if (mounted) setState(() => _files = out);
  }

  Future<void> _submit() async {
    if (_picked == null || _busy) return;
    setState(() => _busy = true);
    try {
      await widget.onPick(_picked!);
    } on BusException catch (e) {
      _error = e.message;
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) => KlaraSheet(
        title: 'Choose a picture',
        message: 'From Pictures, Downloads and the desktop.',
        width: 400,
        onCancel: widget.onCancel,
        onSubmit: _submit,
        buttons: [
          KlaraButton('Cancel', onTap: widget.onCancel),
          KlaraButton('Use Picture', primary: true, onTap: _picked == null || _busy ? null : _submit),
        ],
        child: Column(children: [
          SizedBox(
            height: 200,
            child: _files == null || _files!.isEmpty
                ? Center(child: Text(_files == null ? 'Looking for pictures…' : 'There are no pictures here yet.', style: uiText(color: _muted)))
                : GridView.count(crossAxisCount: 5, mainAxisSpacing: 10, crossAxisSpacing: 10, padding: const EdgeInsets.all(4), children: [
                    for (final f in _files!)
                      GestureDetector(
                        onTap: () => setState(() => _picked = f),
                        child: Container(
                          padding: const EdgeInsets.all(2),
                          decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: f == _picked ? KlaraTokens.accent : const Color(0x00000000), width: 3)),
                          child: ClipOval(
                            child: Image.file(File(f), fit: BoxFit.cover, cacheWidth: 140, errorBuilder: (_, _, _) => const ColoredBox(color: Color(0x1F000000))),
                          ),
                        ),
                      ),
                  ]),
          ),
          if (_error != null) Text(_error!, style: uiText(size: 12, color: _red)),
        ]),
      );
}
