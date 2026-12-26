import 'dart:math' as math;

import 'package:flutter/widgets.dart';

/// Signs of the applets, drawn as vectors so they take any colour and size.
enum AppletGlyph { battery, charging, wifi, wifiOff, ethernet, bluetooth, bluetoothOff, sun, speaker, speakerOff, microphone, keyboard, appearance, controlCenter, lock, headphones, device, bell, moon, music, play, pause, next, previous;

  /// Width for a height of 1.
  double get aspect => switch (this) {
        battery || charging => 2.05,
        wifi || wifiOff => 1.25,
        speaker || speakerOff => 1.2,
        keyboard => 1.45,
        bluetooth || bluetoothOff => 0.7,
        _ => 1.0,
      };
}

class GlyphIcon extends StatelessWidget {
  const GlyphIcon(this.glyph, {super.key, required this.color, this.level = 1, this.size = 15});

  final AppletGlyph glyph;
  final Color color;

  /// Charge, signal or volume, 0..1.
  final double level;

  /// Height.
  final double size;

  @override
  Widget build(BuildContext context) => CustomPaint(size: Size(size * glyph.aspect, size), painter: _Painter(glyph, color, level));
}

class _Painter extends CustomPainter {
  _Painter(this.glyph, this.color, this.level);

  final AppletGlyph glyph;
  final Color color;
  final double level;

  @override
  void paint(Canvas canvas, Size size) {
    final h = size.height, w = size.width;
    final faint = color.withValues(alpha: color.a * 0.35);
    final fill = Paint()..color = color;
    Paint line(double width, [Color? c]) => Paint()
      ..color = c ?? color
      ..style = PaintingStyle.stroke
      ..strokeWidth = width * h
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    void poly(List<(double, double)> p, Paint paint, {bool close = false}) {
      final path = Path()..moveTo(p.first.$1 * h, p.first.$2 * h);
      for (final (x, y) in p.skip(1)) {
        path.lineTo(x * h, y * h);
      }
      if (close) path.close();
      canvas.drawPath(path, paint);
    }

    void slash() => canvas.drawLine(Offset(w * 0.12, h * 0.08), Offset(w * 0.88, h * 0.95), line(0.1));
    RRect box(double l, double t, double r, double b, double radius) => RRect.fromLTRBR(l * h, t * h, r * h, b * h, Radius.circular(radius * h));

    switch (glyph) {
      case AppletGlyph.battery || AppletGlyph.charging:
        final body = box(0.05, 0.12, 1.82, 0.88, 0.22);
        canvas
          ..drawRRect(body, line(0.08, color.withValues(alpha: color.a * 0.55)))
          ..drawRRect(box(1.9, 0.36, 2.02, 0.64, 0.06), Paint()..color = color.withValues(alpha: color.a * 0.55));
        final room = body.deflate(0.12 * h);
        canvas.save();
        canvas.clipRect(Rect.fromLTWH(room.left, 0, room.width * level.clamp(0.04, 1.0), h));
        canvas.drawRRect(room, level <= 0.2 && glyph == AppletGlyph.battery ? (Paint()..color = const Color(0xFFFF453A)) : fill);
        canvas.restore();
        if (glyph == AppletGlyph.charging) {
          final bolt = [(1.06, 0.0), (0.66, 0.56), (0.9, 0.56), (0.8, 1.0), (1.22, 0.42), (0.97, 0.42)];
          canvas.saveLayer(Offset.zero & size, Paint()..blendMode = BlendMode.srcOver);
          poly(bolt, Paint()..color = color.computeLuminance() > 0.5 ? const Color(0xFF30363D) : const Color(0xFFFFFFFF), close: true);
          canvas.restore();
        }
      case AppletGlyph.wifi || AppletGlyph.wifiOff:
        final c = Offset(w / 2, h * 0.9);
        final bars = glyph == AppletGlyph.wifiOff ? 0 : (level * 3).ceil().clamp(1, 3);
        canvas.drawCircle(c.translate(0, -0.05 * h), 0.12 * h, bars > 0 ? fill : (Paint()..color = faint));
        for (var i = 1; i <= 2; i++) {
          canvas.drawArc(Rect.fromCircle(center: c, radius: h * (0.1 + 0.31 * i)), -math.pi * 0.76, math.pi * 0.52, false, line(0.14, bars > i ? color : faint));
        }
        if (glyph == AppletGlyph.wifiOff) slash();
      case AppletGlyph.ethernet:
        poly([(0.35, 0.2), (0.1, 0.5), (0.35, 0.8)], line(0.1));
        poly([(0.65, 0.2), (0.9, 0.5), (0.65, 0.8)], line(0.1));
        for (final x in [0.36, 0.5, 0.64]) {
          canvas.drawCircle(Offset(x * h, 0.5 * h), 0.055 * h, fill);
        }
      case AppletGlyph.bluetooth || AppletGlyph.bluetoothOff:
        final off = glyph == AppletGlyph.bluetoothOff;
        poly([(0.1, 0.28), (0.58, 0.72), (0.35, 0.95), (0.35, 0.05), (0.58, 0.28), (0.1, 0.72)], line(0.09, off ? faint : color));
        if (off) slash();
      case AppletGlyph.sun:
        final c = size.center(Offset.zero);
        canvas.drawCircle(c, 0.22 * h, fill);
        for (var i = 0; i < 8; i++) {
          final d = Offset.fromDirection(i * math.pi / 4);
          canvas.drawLine(c + d * (0.34 * h), c + d * (0.45 * h), line(0.09));
        }
      case AppletGlyph.speaker || AppletGlyph.speakerOff:
        poly([(0.05, 0.36), (0.25, 0.36), (0.5, 0.12), (0.5, 0.88), (0.25, 0.64), (0.05, 0.64)], fill, close: true);
        if (glyph == AppletGlyph.speakerOff) {
          poly([(0.72, 0.36), (1.0, 0.64)], line(0.09));
          poly([(1.0, 0.36), (0.72, 0.64)], line(0.09));
        } else {
          for (var i = 0; i < 3; i++) {
            final on = level > i / 3;
            canvas.drawArc(Rect.fromCircle(center: Offset(0.48 * h, h / 2), radius: h * (0.2 + 0.19 * i)), -math.pi / 4, math.pi / 2, false, line(0.085, on ? color : faint));
          }
        }
      case AppletGlyph.microphone:
        canvas.drawRRect(box(0.35, 0.04, 0.65, 0.6, 0.15), fill);
        canvas.drawArc(Rect.fromCircle(center: Offset(h / 2, 0.45 * h), radius: 0.29 * h), 0, math.pi, false, line(0.08));
        poly([(0.5, 0.75), (0.5, 0.94)], line(0.08));
        poly([(0.34, 0.95), (0.66, 0.95)], line(0.08));
      case AppletGlyph.keyboard:
        canvas.drawRRect(box(0.05, 0.14, 1.4, 0.86, 0.14), line(0.08));
        for (final (y, xs) in [(0.35, [0.27, 0.5, 0.73, 0.96, 1.18]), (0.52, [0.27, 0.5, 0.73, 0.96, 1.18])]) {
          for (final x in xs) {
            canvas.drawCircle(Offset(x * h, y * h), 0.05 * h, fill);
          }
        }
        poly([(0.45, 0.7), (1.0, 0.7)], line(0.08));
      case AppletGlyph.appearance:
        final r = Rect.fromCircle(center: size.center(Offset.zero), radius: 0.42 * h);
        canvas
          ..drawOval(r, line(0.08))
          ..drawArc(r, -math.pi / 2, math.pi, true, fill);
      case AppletGlyph.controlCenter:
        canvas
          ..drawRRect(box(0.04, 0.1, 0.96, 0.46, 0.18), line(0.085))
          ..drawRRect(box(0.04, 0.56, 0.96, 0.92, 0.18), fill)
          ..drawCircle(Offset(0.23 * h, 0.28 * h), 0.11 * h, fill)
          ..drawCircle(Offset(0.77 * h, 0.74 * h), 0.1 * h, Paint()..color = color.computeLuminance() > 0.5 ? const Color(0xFF30363D) : const Color(0xFFFFFFFF));
      case AppletGlyph.lock:
        canvas.drawRRect(box(0.2, 0.44, 0.8, 0.94, 0.1), fill);
        canvas.drawArc(Rect.fromLTRB(0.31 * h, 0.08 * h, 0.69 * h, 0.7 * h), math.pi, math.pi, false, line(0.09));
      case AppletGlyph.headphones:
        canvas.drawArc(Rect.fromLTRB(0.14 * h, 0.1 * h, 0.86 * h, 1.0 * h), math.pi, math.pi, false, line(0.09));
        canvas
          ..drawRRect(box(0.08, 0.54, 0.3, 0.92, 0.08), fill)
          ..drawRRect(box(0.7, 0.54, 0.92, 0.92, 0.08), fill);
      case AppletGlyph.device:
        canvas.drawRRect(box(0.1, 0.16, 0.9, 0.7, 0.08), line(0.08));
        poly([(0.34, 0.88), (0.66, 0.88)], line(0.08));
      case AppletGlyph.bell:
        final p = Path()
          ..moveTo(0.14 * h, 0.74 * h)
          ..quadraticBezierTo(0.25 * h, 0.62 * h, 0.25 * h, 0.42 * h)
          ..cubicTo(0.25 * h, 0.06 * h, 0.75 * h, 0.06 * h, 0.75 * h, 0.42 * h)
          ..quadraticBezierTo(0.75 * h, 0.62 * h, 0.86 * h, 0.74 * h)
          ..close();
        canvas
          ..drawPath(p, line(0.08))
          ..drawArc(Rect.fromCircle(center: Offset(0.5 * h, 0.82 * h), radius: 0.11 * h), 0, math.pi, true, fill);
      case AppletGlyph.moon:
        canvas.drawPath(
          Path.combine(
            PathOperation.difference,
            Path()..addOval(Rect.fromCircle(center: Offset(0.47 * h, 0.53 * h), radius: 0.4 * h)),
            Path()..addOval(Rect.fromCircle(center: Offset(0.68 * h, 0.35 * h), radius: 0.34 * h)),
          ),
          fill,
        );
      case AppletGlyph.music:
        canvas
          ..drawOval(Rect.fromCenter(center: Offset(0.26 * h, 0.78 * h), width: 0.3 * h, height: 0.24 * h), fill)
          ..drawOval(Rect.fromCenter(center: Offset(0.72 * h, 0.7 * h), width: 0.3 * h, height: 0.24 * h), fill);
        poly([(0.37, 0.78), (0.37, 0.2), (0.83, 0.12), (0.83, 0.7)], line(0.08));
        poly([(0.37, 0.27), (0.83, 0.19)], line(0.12));
      case AppletGlyph.play:
        poly([(0.22, 0.1), (0.88, 0.5), (0.22, 0.9)], fill, close: true);
      case AppletGlyph.pause:
        canvas
          ..drawRRect(box(0.2, 0.1, 0.42, 0.9, 0.05), fill)
          ..drawRRect(box(0.58, 0.1, 0.8, 0.9, 0.05), fill);
      case AppletGlyph.next:
        poly([(0.1, 0.16), (0.68, 0.5), (0.1, 0.84)], fill, close: true);
        canvas.drawRRect(box(0.72, 0.16, 0.86, 0.84, 0.04), fill);
      case AppletGlyph.previous:
        poly([(0.9, 0.16), (0.32, 0.5), (0.9, 0.84)], fill, close: true);
        canvas.drawRRect(box(0.14, 0.16, 0.28, 0.84, 0.04), fill);
    }
  }

  @override
  bool shouldRepaint(_Painter o) => o.glyph != glyph || o.color != color || o.level != level;
}
