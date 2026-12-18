import 'dart:math' as math;

import 'package:flutter/widgets.dart';

/// Status glyphs for the Pane, drawn as vectors so they follow the
/// adaptive foreground colour of the bar.
enum PaneGlyph { battery, wifi, controlCenter, focus }

class PaneGlyphIcon extends StatelessWidget {
  const PaneGlyphIcon(this.glyph, {super.key, required this.color, this.level = 1.0});

  final PaneGlyph glyph;
  final Color color;

  /// Battery charge (0..1); ignored by other glyphs.
  final double level;

  @override
  Widget build(BuildContext context) {
    final size = switch (glyph) {
      PaneGlyph.battery => const Size(27, 13),
      PaneGlyph.wifi => const Size(18, 14),
      PaneGlyph.controlCenter => const Size(16, 14),
      PaneGlyph.focus => const Size(15, 15),
    };
    return CustomPaint(size: size, painter: _GlyphPainter(glyph, color, level));
  }
}

class _GlyphPainter extends CustomPainter {
  _GlyphPainter(this.glyph, this.color, this.level);

  final PaneGlyph glyph;
  final Color color;
  final double level;

  @override
  void paint(Canvas canvas, Size size) {
    final fill = Paint()..color = color;
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4;
    switch (glyph) {
      case PaneGlyph.battery:
        final body = RRect.fromRectAndRadius(
          Rect.fromLTWH(0.7, 0.7, size.width - 3.6, size.height - 1.4),
          const Radius.circular(3.6),
        );
        canvas.drawRRect(body, stroke..color = color.withValues(alpha: 0.55));
        final inner = body.outerRect.deflate(2.1);
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(inner.left, inner.top, inner.width * level.clamp(0.0, 1.0), inner.height),
            const Radius.circular(2),
          ),
          fill,
        );
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(size.width - 2.2, size.height / 2 - 2.2, 2.2, 4.4),
            const Radius.circular(1),
          ),
          Paint()..color = color.withValues(alpha: 0.55),
        );
      case PaneGlyph.wifi:
        final c = Offset(size.width / 2, size.height - 1);
        final p = Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.0
          ..strokeCap = StrokeCap.round;
        for (final r in [5.6, 9.6, 13.4]) {
          canvas.drawArc(Rect.fromCircle(center: c, radius: r), -math.pi * 3 / 4, math.pi / 2, false, p);
        }
        canvas.drawCircle(c.translate(0, -0.6), 1.7, fill);
      case PaneGlyph.controlCenter:
        // Two toggle pills.
        final h = size.height * 0.40;
        final top = RRect.fromRectAndRadius(Rect.fromLTWH(0.7, 0.7, size.width - 1.4, h), Radius.circular(h / 2));
        final bottom = top.shift(Offset(0, size.height - h - 1.4));
        canvas.drawRRect(top, stroke);
        canvas.drawRRect(bottom, stroke);
        canvas.drawCircle(Offset(top.left + h / 2, top.center.dy), h / 2 - 1.6, fill);
        canvas.drawCircle(Offset(bottom.right - h / 2, bottom.center.dy), h / 2 - 1.6, fill);
      case PaneGlyph.focus:
        // Circle with a crescent: "do not disturb / focus".
        final c = size.center(Offset.zero);
        final r = size.shortestSide / 2 - 0.8;
        canvas.drawCircle(c, r, stroke);
        final moon = Path()
          ..addOval(Rect.fromCircle(center: c, radius: r * 0.58));
        final cut = Path()
          ..addOval(Rect.fromCircle(center: c.translate(r * 0.32, -r * 0.22), radius: r * 0.5));
        canvas.drawPath(Path.combine(PathOperation.difference, moon, cut), fill);
    }
  }

  @override
  bool shouldRepaint(_GlyphPainter old) => old.glyph != glyph || old.color != color || old.level != level;
}
