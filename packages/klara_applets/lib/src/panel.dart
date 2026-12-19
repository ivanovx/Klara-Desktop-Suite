import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:klara_ui/klara_ui.dart';

import 'glyphs.dart';

/// Colours on a panel; panels follow the dark glass setting.
class PanelColors {
  PanelColors.of(BuildContext context) : dark = GlassSettings.of(context).dark;

  final bool dark;

  Color get text => dark ? const Color(0xF0FFFFFF) : const Color(0xE0000000);
  Color get muted => text.withValues(alpha: 0.62);
  Color get hover => (dark ? const Color(0xFFFFFFFF) : const Color(0xFF000000)).withValues(alpha: 0.10);
  Color get fill => (dark ? const Color(0xFFFFFFFF) : const Color(0xFF000000)).withValues(alpha: 0.12);
  Color get error => dark ? const Color(0xFFFF6961) : const Color(0xFFD70015);

  TextStyle style({double size = 13, FontWeight weight = FontWeight.w400, Color? color}) => KlaraTokens.text.copyWith(fontSize: size, fontWeight: weight, color: color ?? text);
}

/// Title with its switch, the applet's content, an error, a way to Settings.
class PanelFrame extends StatelessWidget {
  const PanelFrame({super.key, required this.title, this.width = 300, this.toggle, this.error, this.settingsLabel, this.onSettings, required this.child});

  final String title;
  final double width;
  final (bool, ValueChanged<bool>)? toggle;
  final String? error;
  final String? settingsLabel;
  final VoidCallback? onSettings;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final c = PanelColors.of(context);
    return SizedBox(
      width: width,
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(9, 6, 9, 6),
          child: Row(children: [
            Expanded(child: Text(title, style: c.style(weight: FontWeight.w700))),
            if (toggle case (final on, final set)) KlaraSwitch(value: on, onChanged: set),
          ]),
        ),
        if (error != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(9, 0, 9, 8),
            child: Text(error!, style: c.style(size: 12, color: c.error)),
          ),
        Flexible(child: SingleChildScrollView(child: child)),
        if (settingsLabel != null) ...[
          const PanelDivider(),
          PanelRow(title: settingsLabel!, onTap: onSettings),
        ],
      ]),
    );
  }
}

class PanelDivider extends StatelessWidget {
  const PanelDivider({super.key});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 9),
        child: SizedBox(height: 1, child: ColoredBox(color: PanelColors.of(context).fill)),
      );
}

class PanelSection extends StatelessWidget {
  const PanelSection(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    final c = PanelColors.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(9, 8, 9, 4),
      child: Text(text, style: c.style(size: 11.5, weight: FontWeight.w600, color: c.muted)),
    );
  }
}

/// One line of text where a list would be.
class PanelNote extends StatelessWidget {
  const PanelNote(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    final c = PanelColors.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(9, 4, 9, 8),
      child: Text.rich(symbolText(text), style: c.style(size: 12, color: c.muted)),
    );
  }
}

/// A line that can be picked: round sign, title, small print, something at
/// the end.
class PanelRow extends StatefulWidget {
  const PanelRow({super.key, this.glyph, this.level = 1, this.on = false, required this.title, this.subtitle, this.trailing, this.onTap, this.checked});

  final AppletGlyph? glyph;
  final double level;

  /// The sign is lit: connected, in use.
  final bool on;
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;

  /// A tick in front, for "one of these".
  final bool? checked;

  @override
  State<PanelRow> createState() => _PanelRowState();
}

class _PanelRowState extends State<PanelRow> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final c = PanelColors.of(context);
    final w = widget;
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: w.onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 28),
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
          decoration: BoxDecoration(color: _hover && w.onTap != null ? c.hover : null, borderRadius: BorderRadius.circular(7)),
          child: Row(children: [
            if (w.checked != null) SizedBox(width: 18, child: w.checked! ? Text('✓', style: c.style(size: 12)) : null),
            if (w.glyph != null) ...[PanelSign(w.glyph!, on: w.on, level: w.level), const SizedBox(width: 9)],
            Expanded(
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(w.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: c.style()),
                if (w.subtitle != null) Text(w.subtitle!, maxLines: 1, overflow: TextOverflow.ellipsis, style: c.style(size: 11, color: c.muted)),
              ]),
            ),
            if (w.trailing != null) ...[const SizedBox(width: 8), w.trailing!],
          ]),
        ),
      ),
    );
  }
}

/// A sign in a circle: blue when on.
class PanelSign extends StatelessWidget {
  const PanelSign(this.glyph, {super.key, this.on = false, this.level = 1, this.size = 26, this.onTap});

  final AppletGlyph glyph;
  final bool on;
  final double level;
  final double size;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = PanelColors.of(context);
    return Semantics(
      button: onTap != null,
      toggled: onTap == null ? null : on,
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: KlaraTokens.fast,
          width: size,
          height: size,
          alignment: Alignment.center,
          decoration: BoxDecoration(shape: BoxShape.circle, color: on ? KlaraTokens.accent : c.fill),
          child: GlyphIcon(glyph, color: on ? const Color(0xFFFFFFFF) : c.text, level: level, size: math.min(size * 0.5, size * 0.66 / glyph.aspect)),
        ),
      ),
    );
  }
}

/// A thick slider with its sign inside, as in Control Centre. The wheel
/// works on it too.
class PanelSlider extends StatelessWidget {
  const PanelSlider({super.key, required this.glyph, required this.value, required this.onChanged, this.onGlyph});

  final AppletGlyph glyph;

  /// 0..1
  final double value;
  final ValueChanged<double> onChanged;

  /// The sign is a button (mute).
  final VoidCallback? onGlyph;

  static const _h = 24.0;

  @override
  Widget build(BuildContext context) {
    final c = PanelColors.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      child: LayoutBuilder(builder: (context, box) {
        final w = box.maxWidth;
        void at(Offset p) => onChanged(((p.dx - _h / 2) / (w - _h)).clamp(0.0, 1.0));
        return Semantics(
          slider: true,
          value: '${(value * 100).round()}%',
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: (d) {
              if (onGlyph != null && d.localPosition.dx < _h) return;
              at(d.localPosition);
            },
            onTapUp: (d) {
              if (onGlyph != null && d.localPosition.dx < _h) onGlyph!();
            },
            onHorizontalDragUpdate: (d) => at(d.localPosition),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(_h / 2),
              child: SizedBox(
                height: _h,
                child: Stack(children: [
                  Positioned.fill(child: ColoredBox(color: c.fill)),
                  Positioned(
                    left: 0,
                    top: 0,
                    bottom: 0,
                    width: _h + (w - _h) * value.clamp(0.0, 1.0),
                    child: const DecoratedBox(
                      decoration: BoxDecoration(color: Color(0xFFFFFFFF), borderRadius: BorderRadius.all(Radius.circular(_h / 2)), boxShadow: [BoxShadow(color: Color(0x40000000), blurRadius: 3)]),
                    ),
                  ),
                  Positioned(left: 0, top: 0, bottom: 0, width: _h, child: Center(child: GlyphIcon(glyph, color: const Color(0xFF6E6E73), size: 13, level: value))),
                ]),
              ),
            ),
          ),
        );
      }),
    );
  }
}

class PanelButton extends StatelessWidget {
  const PanelButton(this.label, {super.key, required this.onTap, this.primary = false});

  final String label;
  final VoidCallback? onTap;
  final bool primary;

  @override
  Widget build(BuildContext context) {
    final c = PanelColors.of(context);
    return Semantics(
      button: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Opacity(
          opacity: onTap == null ? 0.4 : 1,
          child: Container(
            height: 24,
            padding: const EdgeInsets.symmetric(horizontal: 11),
            decoration: BoxDecoration(color: primary ? KlaraTokens.accent : c.fill, borderRadius: BorderRadius.circular(6)),
            child: Center(widthFactor: 1, child: Text(label, style: c.style(size: 12, weight: FontWeight.w500, color: primary ? const Color(0xFFFFFFFF) : null))),
          ),
        ),
      ),
    );
  }
}

/// A part of Control Centre: the sign switches, the rest opens the panel.
class PanelTile extends StatelessWidget {
  const PanelTile({super.key, required this.glyph, required this.on, required this.title, this.subtitle, this.level = 1, this.onToggle, this.onOpen});

  final AppletGlyph glyph;
  final bool on;
  final String title;
  final String? subtitle;
  final double level;
  final VoidCallback? onToggle;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final c = PanelColors.of(context);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onOpen,
      child: Row(children: [
        PanelSign(glyph, on: on, level: level, size: 30, onTap: onToggle ?? onOpen),
        const SizedBox(width: 8),
        Expanded(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: c.style(size: 12.5, weight: FontWeight.w600)),
            if (subtitle != null) Text(subtitle!, maxLines: 1, overflow: TextOverflow.ellipsis, style: c.style(size: 11, color: c.muted)),
          ]),
        ),
      ]),
    );
  }
}
