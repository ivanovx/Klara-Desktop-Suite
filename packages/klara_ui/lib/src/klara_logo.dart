import 'package:flutter/widgets.dart';

/// The Klara mark: a four-pointed spark. Used as the system menu in the Pane.
class KlaraLogo extends StatelessWidget {
  const KlaraLogo({super.key, this.size = 16, required this.color, this.shadows});

  final double size;
  final Color color;
  final List<Shadow>? shadows;

  @override
  Widget build(BuildContext context) => CustomPaint(
        size: Size.square(size),
        painter: _SparkPainter(color, shadows),
      );
}

class _SparkPainter extends CustomPainter {
  _SparkPainter(this.color, this.shadows);

  final Color color;
  final List<Shadow>? shadows;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.shortestSide / 2;
    final k = r * 0.18; // how "pinched" the waist is
    final path = Path()
      ..moveTo(c.dx, c.dy - r)
      ..cubicTo(c.dx + k * 0.4, c.dy - k, c.dx + k, c.dy - k * 0.4, c.dx + r, c.dy)
      ..cubicTo(c.dx + k, c.dy + k * 0.4, c.dx + k * 0.4, c.dy + k, c.dx, c.dy + r)
      ..cubicTo(c.dx - k * 0.4, c.dy + k, c.dx - k, c.dy + k * 0.4, c.dx - r, c.dy)
      ..cubicTo(c.dx - k, c.dy - k * 0.4, c.dx - k * 0.4, c.dy - k, c.dx, c.dy - r)
      ..close();
    for (final s in shadows ?? const <Shadow>[]) {
      canvas.drawPath(path.shift(s.offset), s.toPaint());
    }
    canvas.drawPath(path, Paint()..color = color);
    // Small companion spark, top-right.
    final small = Path()
      ..addOval(Rect.fromCircle(center: c + Offset(r * 0.72, -r * 0.72), radius: r * 0.13));
    canvas.drawPath(small, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_SparkPainter old) => old.color != color || old.shadows != shadows;
}
