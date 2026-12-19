import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'glass_surface.dart';
import 'tokens.dart';

const _ink = Color(0xE0000000);

TextStyle uiText({double size = 13, FontWeight weight = FontWeight.w400, Color color = _ink}) =>
    KlaraTokens.text.copyWith(fontSize: size, fontWeight: weight, color: color);

/// Single-line text field in the Klara look.
class KlaraField extends StatefulWidget {
  const KlaraField({
    super.key,
    required this.controller,
    this.focusNode,
    this.placeholder = '',
    this.obscure = false,
    this.autofocus = false,
    this.enabled = true,
    this.onSubmitted,
    this.onChanged,
    this.width,
  });

  final TextEditingController controller;
  final FocusNode? focusNode;
  final String placeholder;
  final bool obscure;
  final bool autofocus;
  final bool enabled;
  final ValueChanged<String>? onSubmitted;
  final ValueChanged<String>? onChanged;
  final double? width;

  @override
  State<KlaraField> createState() => _KlaraFieldState();
}

class _KlaraFieldState extends State<KlaraField> {
  FocusNode? _own;
  FocusNode get _focus => widget.focusNode ?? (_own ??= FocusNode());

  @override
  void dispose() {
    _own?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: widget.enabled ? _focus.requestFocus : null,
      child: ListenableBuilder(
        listenable: Listenable.merge([_focus, widget.controller]),
        builder: (context, _) => Container(
          width: widget.width,
          height: 26,
          padding: const EdgeInsets.symmetric(horizontal: 7),
          alignment: Alignment.centerLeft,
          decoration: BoxDecoration(
            color: const Color(0xFFFFFFFF),
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: _focus.hasFocus ? KlaraTokens.accent : const Color(0x33000000), width: _focus.hasFocus ? 2 : 1),
          ),
          child: Stack(children: [
            if (widget.controller.text.isEmpty && widget.placeholder.isNotEmpty)
              Text(widget.placeholder, maxLines: 1, style: uiText(color: const Color(0x59000000))),
            EditableText(
              controller: widget.controller,
              focusNode: _focus,
              autofocus: widget.autofocus,
              readOnly: !widget.enabled,
              obscureText: widget.obscure,
              obscuringCharacter: '•',
              enableSuggestions: !widget.obscure,
              autocorrect: false,
              // Never offer to copy a hidden password.
              enableInteractiveSelection: !widget.obscure,
              style: uiText(size: 13),
              cursorColor: KlaraTokens.accent,
              backgroundCursorColor: const Color(0x33000000),
              selectionColor: KlaraTokens.accent.withValues(alpha: 0.3),
              onSubmitted: widget.onSubmitted,
              onChanged: widget.onChanged,
            ),
          ]),
        ),
      ),
    );
  }
}

class KlaraButton extends StatefulWidget {
  const KlaraButton(this.label, {super.key, required this.onTap, this.primary = false, this.danger = false});

  final String label;

  /// Null disables the button.
  final VoidCallback? onTap;
  final bool primary;
  final bool danger;

  @override
  State<KlaraButton> createState() => _KlaraButtonState();
}

class _KlaraButtonState extends State<KlaraButton> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final on = widget.onTap != null;
    final fill = widget.primary ? KlaraTokens.accent : const Color(0x14000000);
    final text = widget.primary ? const Color(0xFFFFFFFF) : (widget.danger ? const Color(0xFFD70015) : _ink);
    return Semantics(
      button: true,
      child: GestureDetector(
        onTapDown: on ? (_) => setState(() => _down = true) : null,
        onTapCancel: () => setState(() => _down = false),
        onTapUp: (_) => setState(() => _down = false),
        onTap: widget.onTap,
        child: Opacity(
          opacity: on ? 1 : 0.4,
          child: Container(
            height: 28,
            constraints: const BoxConstraints(minWidth: 72),
            padding: const EdgeInsets.symmetric(horizontal: 14),
            decoration: BoxDecoration(
              color: _down ? Color.alphaBlend(const Color(0x26000000), fill) : fill,
              borderRadius: BorderRadius.circular(7),
            ),
            child: Center(widthFactor: 1, child: Text.rich(symbolText(widget.label), style: uiText(weight: FontWeight.w500, color: text))),
          ),
        ),
      ),
    );
  }
}

class KlaraSwitch extends StatelessWidget {
  const KlaraSwitch({super.key, required this.value, required this.onChanged});

  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) => Semantics(
        toggled: value,
        child: GestureDetector(
          onTap: onChanged == null ? null : () => onChanged!(!value),
          child: Opacity(
            opacity: onChanged == null ? 0.4 : 1,
            child: AnimatedContainer(
              duration: KlaraTokens.fast,
              width: 38,
              height: 22,
              padding: const EdgeInsets.all(2),
              alignment: value ? Alignment.centerRight : Alignment.centerLeft,
              decoration: BoxDecoration(color: value ? const Color(0xFF34C759) : const Color(0x29000000), borderRadius: BorderRadius.circular(11)),
              child: Container(
                width: 18,
                height: 18,
                decoration: const BoxDecoration(color: Color(0xFFFFFFFF), shape: BoxShape.circle, boxShadow: [BoxShadow(color: Color(0x33000000), blurRadius: 2, offset: Offset(0, 1))]),
              ),
            ),
          ),
        ),
      );
}

/// A modal panel: icon or picture, title, text, then [child] and [buttons].
/// Return presses the primary button through the fields; Esc is [onCancel].
class KlaraSheet extends StatelessWidget {
  const KlaraSheet({super.key, this.leading, required this.title, this.message, this.child, required this.buttons, this.width = 340, this.onCancel, this.onSubmit, this.hasFields = false, this.solid = false});

  final Widget? leading;
  final String title;
  final String? message;
  final Widget? child;
  final List<Widget> buttons;
  final double width;
  final VoidCallback? onCancel;
  final VoidCallback? onSubmit;

  /// A field in [child] takes the keyboard.
  final bool hasFields;

  /// No glass: over dark content its text would be hard to read.
  final bool solid;

  @override
  Widget build(BuildContext context) {
    return Focus(
      autofocus: !hasFields,
      onKeyEvent: (_, e) {
        if (e is! KeyDownEvent) return KeyEventResult.ignored;
        if (e.logicalKey == LogicalKeyboardKey.escape && onCancel != null) {
          onCancel!();
          return KeyEventResult.handled;
        }
        if ((e.logicalKey == LogicalKeyboardKey.enter || e.logicalKey == LogicalKeyboardKey.numpadEnter) && onSubmit != null) {
          onSubmit!();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: TweenAnimationBuilder<double>(
        tween: Tween(begin: 0.94, end: 1),
        duration: KlaraTokens.medium,
        curve: Curves.easeOutBack,
        builder: (_, v, child) => Transform.scale(scale: v, child: child),
        child: _surface(
          child: SizedBox(
            width: width,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(22, 22, 22, 18),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                if (leading != null) ...[leading!, const SizedBox(height: 12)],
                Text(title, textAlign: TextAlign.center, style: uiText(weight: FontWeight.w700)),
                if (message != null) ...[
                  const SizedBox(height: 6),
                  Text(message!, textAlign: TextAlign.center, style: uiText(size: 11.5, color: const Color(0xB3000000))),
                ],
                if (child != null) ...[const SizedBox(height: 14), child!],
                const SizedBox(height: 18),
                Align(alignment: Alignment.centerRight, child: Wrap(spacing: 8, runSpacing: 8, children: buttons)),
              ]),
            ),
          ),
        ),
      ),
    );
  }

  Widget _surface({required Widget child}) => solid
      ? DecoratedBox(
          decoration: BoxDecoration(
            color: const Color(0xFFF2F2F5),
            borderRadius: BorderRadius.circular(18),
            boxShadow: const [BoxShadow(color: Color(0x66000000), blurRadius: 30, offset: Offset(0, 12))],
          ),
          child: child,
        )
      : GlassSurface(borderRadius: BorderRadius.circular(18), tint: const Color(0xFFF2F2F5), child: child);
}

class KlaraCheck extends StatelessWidget {
  const KlaraCheck({super.key, required this.value, required this.label, required this.onChanged});

  final bool value;
  final String label;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => onChanged(!value),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Container(
            width: 14,
            height: 14,
            decoration: BoxDecoration(
              color: value ? KlaraTokens.accent : const Color(0xFFFFFFFF),
              borderRadius: BorderRadius.circular(4),
              border: Border.all(color: const Color(0x40000000)),
            ),
            child: value ? const Center(child: Text('✓', style: TextStyle(fontSize: 10, height: 1, color: Color(0xFFFFFFFF)))) : null,
          ),
          const SizedBox(width: 7),
          Flexible(child: Text(label, style: uiText(size: 12))),
        ]),
      );
}

/// Shakes its child "no" whenever [times] grows.
class Shake extends StatefulWidget {
  const Shake({super.key, required this.times, required this.child});

  final int times;
  final Widget child;

  @override
  State<Shake> createState() => _ShakeState();
}

// The child must keep its place in the tree: a text field that is built anew
// has the focus but no longer gets any text.
class _ShakeState extends State<Shake> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 420), value: 1);

  @override
  void didUpdateWidget(Shake old) {
    super.didUpdateWidget(old);
    if (old.times != widget.times) _c.forward(from: 0);
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: _c,
        builder: (_, child) => Transform.translate(offset: Offset(math.sin(_c.value * math.pi * 6) * 10 * (1 - _c.value), 0), child: child),
        child: widget.child,
      );
}

/// ⌘ ⌥ ⇧ ⌫ are missing in most UI fonts; the one Skal brings has them.
TextSpan symbolText(String text) => TextSpan(children: [
      for (final r in text.runes)
        TextSpan(
          text: String.fromCharCode(r),
          style: r < 0x2190 ? null : const TextStyle(fontFamily: 'packages/klara_skal/Skal Mono', fontFamilyFallback: ['DejaVu Sans']),
        ),
    ]);
