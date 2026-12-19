import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:klara_applets/klara_applets.dart';
import 'package:klara_session/klara_session.dart';
import 'package:klara_ui/klara_ui.dart';

import '../wallpaper.dart';
import 'widgets.dart';

const _white = Color(0xFFFFFFFF);

/// Result of a try: null is success, else what to show.
typedef LoginAttempt = Future<String?> Function(Account account, String password);

/// The login and lock screen: date and a big clock at the top, the person
/// and the password at the bottom, over the plain wallpaper.
class LoginView extends StatefulWidget {
  const LoginView({super.key, required this.accounts, required this.onLogin, this.initial = 0, this.actions = const [], this.note, this.keyboard});

  /// Shows which language the password is typed in; a click changes it.
  final KeyboardService? keyboard;

  /// One: that person. Several: pictures to choose from.
  final List<Account> accounts;
  final int initial;
  final LoginAttempt onLogin;

  /// Below everything, e.g. Sleep / Restart / Shut Down.
  final List<(String label, VoidCallback onTap)> actions;

  /// Shown instead of the password field (nobody can log in).
  final String? note;

  @override
  State<LoginView> createState() => _LoginViewState();
}

class _LoginViewState extends State<LoginView> {
  final TextEditingController _password = TextEditingController();
  final FocusNode _focus = FocusNode();
  late int _selected = widget.accounts.isEmpty ? 0 : widget.initial.clamp(0, widget.accounts.length - 1);
  bool _busy = false;
  int _wrong = 0;
  String? _message;
  bool _caps = HardwareKeyboard.instance.lockModesEnabled.contains(KeyboardLockMode.capsLock);

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKey);
    _focusField();
  }

  void _focusField() => WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _focus.requestFocus();
      });

  bool _onKey(KeyEvent e) {
    final caps = HardwareKeyboard.instance.lockModesEnabled.contains(KeyboardLockMode.capsLock);
    if (caps != _caps) setState(() => _caps = caps);
    if (e is KeyDownEvent) {
      // Typing works wherever the last click went.
      if (!_focus.hasFocus) _focus.requestFocus();
      final n = widget.accounts.length;
      if (n > 1 && _password.text.isEmpty && !_busy) {
        if (e.logicalKey == LogicalKeyboardKey.arrowLeft) _select((_selected - 1) % n);
        if (e.logicalKey == LogicalKeyboardKey.arrowRight) _select((_selected + 1) % n);
      }
      if (e.logicalKey == LogicalKeyboardKey.escape && !_busy) _password.clear();
    }
    return false;
  }

  void _select(int i) {
    if (_busy) return;
    setState(() {
      if (i != _selected) {
        _password.clear();
        _message = null;
      }
      _selected = i;
    });
    _focusField();
  }

  Future<void> _submit() async {
    if (_busy || widget.accounts.isEmpty) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    final password = _password.text;
    final error = await widget.onLogin(widget.accounts[_selected], password);
    if (!mounted) return;
    _password.clear();
    setState(() {
      // After success the screen goes away; until then nothing more to type.
      _busy = error == null;
      _message = error;
      if (error != null) _wrong++;
    });
    if (error != null) _focusField();
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    _password.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, box) {
      final many = widget.accounts.length > 1;
      return Stack(children: [
        const Positioned.fill(child: KlaraWallpaper()),
        const Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color(0x40000000), Color(0x00000000), Color(0x00000000), Color(0x66000000)],
                stops: [0, 0.35, 0.6, 1],
              ),
            ),
          ),
        ),
        Positioned(top: box.maxHeight * 0.09, left: 0, right: 0, child: LockClock(size: (box.maxHeight * 0.135).clamp(56.0, 128.0))),
        Positioned(
          left: 0,
          right: 0,
          bottom: widget.actions.isEmpty ? 56 : 96,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            if (widget.accounts.isNotEmpty)
              Wrap(alignment: WrapAlignment.center, spacing: 26, runSpacing: 16, children: [
                for (final (i, a) in widget.accounts.indexed) _person(a, i == _selected, many, () => _select(i)),
              ]),
            const SizedBox(height: 12),
            if (widget.note != null)
              SizedBox(width: 420, child: Text(widget.note!, textAlign: TextAlign.center, style: _style(13)))
            else
              Shake(times: _wrong, child: _field()),
            SizedBox(
              height: 40,
              child: Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(_message ?? (_caps ? 'Caps Lock is on' : ''), textAlign: TextAlign.center, style: _style(12)),
              ),
            ),
          ]),
        ),
        if (widget.keyboard case final k?)
          Positioned(
            top: 10,
            right: 14,
            child: ListenableBuilder(
              listenable: k,
              builder: (context, _) => k.sources.length < 2
                  ? const SizedBox.shrink()
                  : GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: k.next,
                      child: Padding(
                        padding: const EdgeInsets.all(6),
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          Text(k.active.label, style: _style(12)),
                          const SizedBox(width: 7),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                            decoration: BoxDecoration(border: Border.all(color: _white, width: 1.2), borderRadius: BorderRadius.circular(4)),
                            child: Text(k.badge(k.activeIndex), style: _style(11, weight: FontWeight.w700)),
                          ),
                        ]),
                      ),
                    ),
            ),
          ),
        if (widget.actions.isNotEmpty)
          Positioned(
            left: 0,
            right: 0,
            bottom: 26,
            child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              for (final (label, onTap) in widget.actions)
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: onTap,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 18),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      CustomPaint(size: const Size.square(26), painter: _ActionPainter(label)),
                      const SizedBox(height: 5),
                      Text(label, style: _style(11.5)),
                    ]),
                  ),
                ),
            ]),
          ),
      ]);
    });
  }

  static TextStyle _style(double size, {FontWeight weight = FontWeight.w500}) => KlaraTokens.text.copyWith(
      fontSize: size, fontWeight: weight, color: _white, shadows: const [Shadow(color: Color(0x80000000), blurRadius: 5, offset: Offset(0, 0.5))]);

  Widget _person(Account a, bool selected, bool many, VoidCallback onTap) => GestureDetector(
        onTap: onTap,
        child: AnimatedOpacity(
          duration: KlaraTokens.medium,
          opacity: selected ? 1 : 0.6,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            AnimatedContainer(
              duration: KlaraTokens.medium,
              padding: const EdgeInsets.all(3),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(color: many && selected ? _white : const Color(0x00FFFFFF), width: 2),
                boxShadow: const [BoxShadow(color: Color(0x40000000), blurRadius: 14)],
              ),
              child: AvatarView(account: a, size: many ? 60 : 72),
            ),
            const SizedBox(height: 8),
            Text(a.realName, style: _style(15, weight: FontWeight.w600)),
          ]),
        ),
      );

  Widget _field() => ListenableBuilder(
        listenable: _password,
        builder: (context, _) => GestureDetector(
          onTap: _focus.requestFocus,
          child: Container(
            width: 196,
            height: 30,
            padding: const EdgeInsets.only(left: 13, right: 4),
            decoration: BoxDecoration(
              color: const Color(0x4DFFFFFF),
              borderRadius: BorderRadius.circular(15),
              border: Border.all(color: const Color(0x40FFFFFF), width: 0.5),
            ),
            child: Row(children: [
              Expanded(
                child: Stack(alignment: Alignment.centerLeft, children: [
                  if (_password.text.isEmpty && !_busy) Text('Enter Password', style: _style(12.5).copyWith(color: const Color(0xB3FFFFFF))),
                  Focus(
                    onKeyEvent: (_, e) {
                      if (e.logicalKey != LogicalKeyboardKey.enter && e.logicalKey != LogicalKeyboardKey.numpadEnter) return KeyEventResult.ignored;
                      if (e is KeyDownEvent) _submit();
                      return KeyEventResult.handled;
                    },
                    child: EditableText(
                    controller: _password,
                    focusNode: _focus,
                    readOnly: _busy,
                    obscureText: true,
                    obscuringCharacter: '•',
                    enableSuggestions: false,
                    autocorrect: false,
                    enableInteractiveSelection: false,
                    style: _style(17).copyWith(letterSpacing: 1.5, height: 1),
                    cursorColor: _white,
                    backgroundCursorColor: const Color(0x33FFFFFF),
                    onSubmitted: (_) => _submit(),
                  )),
                ]),
              ),
              if (_busy)
                const _Spinner()
              else if (_password.text.isNotEmpty)
                GestureDetector(
                  onTap: _submit,
                  child: Container(
                    width: 22,
                    height: 22,
                    decoration: const BoxDecoration(color: Color(0x59FFFFFF), shape: BoxShape.circle),
                    child: CustomPaint(painter: _ArrowPainter()),
                  ),
                ),
            ]),
          ),
        ),
      );
}

/// "Friday, 18 December" over "21:34".
class LockClock extends StatefulWidget {
  const LockClock({super.key, required this.size});

  final double size;

  static const _days = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
  static const _months = [
    'January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December', //
  ];

  static (String, String) textFor(DateTime t) =>
      ('${_days[t.weekday - 1]}, ${t.day} ${_months[t.month - 1]}', '${t.hour}:${t.minute.toString().padLeft(2, '0')}');

  @override
  State<LockClock> createState() => _LockClockState();
}

class _LockClockState extends State<LockClock> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _arm();
  }

  void _arm() {
    final n = DateTime.now();
    _timer = Timer(Duration(milliseconds: 60000 - n.second * 1000 - n.millisecond + 20), () {
      if (!mounted) return;
      setState(() {});
      _arm();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final (date, time) = LockClock.textFor(DateTime.now());
    TextStyle style(double size, FontWeight w) => KlaraTokens.text.copyWith(
        fontSize: size, fontWeight: w, height: 1.05, color: const Color(0xE6FFFFFF), shadows: const [Shadow(color: Color(0x33000000), blurRadius: 12)]);
    return Column(children: [
      Text(date, style: style(widget.size * 0.2, FontWeight.w600)),
      Text(time, style: style(widget.size, FontWeight.w600).copyWith(letterSpacing: -widget.size * 0.02)),
    ]);
  }
}

class _Spinner extends StatefulWidget {
  const _Spinner();

  @override
  State<_Spinner> createState() => _SpinnerState();
}

class _SpinnerState extends State<_Spinner> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 900))..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.all(4),
        child: RotationTransition(turns: _c, child: CustomPaint(size: const Size.square(14), painter: _ArcPainter())),
      );
}

class _ArcPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) => canvas.drawArc(
      Offset.zero & size,
      0,
      4.4,
      false,
      Paint()
        ..color = _white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..strokeCap = StrokeCap.round);

  @override
  bool shouldRepaint(_ArcPainter old) => false;
}

class _ArrowPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size s) {
    final p = Paint()
      ..color = _white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.8
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final w = s.width, h = s.height;
    canvas
      ..drawLine(Offset(w * 0.28, h / 2), Offset(w * 0.72, h / 2), p)
      ..drawPath(
          Path()
            ..moveTo(w * 0.53, h * 0.31)
            ..lineTo(w * 0.72, h / 2)
            ..lineTo(w * 0.53, h * 0.69),
          p);
  }

  @override
  bool shouldRepaint(_ArrowPainter old) => false;
}

/// Moon, turning arrow, power sign.
class _ActionPainter extends CustomPainter {
  _ActionPainter(this.label);

  final String label;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width;
    final c = Offset(s / 2, s / 2);
    canvas.drawCircle(c, s / 2, Paint()..color = const Color(0x40FFFFFF));
    final p = Paint()
      ..color = _white
      ..style = PaintingStyle.stroke
      ..strokeWidth = s / 15
      ..strokeCap = StrokeCap.round;
    final r = s * 0.24;
    switch (label) {
      case 'Sleep':
        canvas.drawPath(
            Path.combine(PathOperation.difference, Path()..addOval(Rect.fromCircle(center: c, radius: r)),
                Path()..addOval(Rect.fromCircle(center: c.translate(r * 0.6, -r * 0.35), radius: r * 0.9))),
            Paint()..color = _white);
      case 'Restart':
        canvas.drawArc(Rect.fromCircle(center: c, radius: r), -1.1, 5.2, false, p);
        final tip = c + Offset.fromDirection(-1.1, r);
        canvas
          ..drawLine(tip, tip.translate(-s * 0.13, -s * 0.03), p)
          ..drawLine(tip, tip.translate(-s * 0.01, s * 0.13), p);
      default:
        canvas
          ..drawArc(Rect.fromCircle(center: c, radius: r), -0.95, 5.05, false, p)
          ..drawLine(c.translate(0, -r * 1.2), c.translate(0, -r * 0.15), p);
    }
  }

  @override
  bool shouldRepaint(_ActionPainter old) => old.label != label;
}
