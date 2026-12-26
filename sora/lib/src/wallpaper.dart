import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'wallpapers.dart';

/// The chosen wallpaper, wherever the desktop shows it.
class KlaraWallpaper extends StatelessWidget {
  const KlaraWallpaper({super.key});

  @override
  Widget build(BuildContext context) => WallpaperView(WallpaperScope.of(context)?.current ?? const WallpaperChoice('', ''));
}

/// Fills its place with [choice]. Photos are decoded once for the screen and
/// once for all small pictures, never in full.
class WallpaperView extends StatelessWidget {
  const WallpaperView(this.choice, {super.key});

  final WallpaperChoice choice;

  static const _small = 480;

  @override
  Widget build(BuildContext context) {
    final file = choice.file;
    if (file == null) return const _Dunes();
    return LayoutBuilder(builder: (context, box) {
      final ratio = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1;
      // Wide enough also when a 3:2 photo is cut at the sides.
      final width = (math.max(box.maxWidth, box.maxHeight * 1.5) * ratio).ceil();
      return RepaintBoundary(
        child: Image(
          image: ResizeImage(FileImage(file), width: math.max(width, _small)),
          fit: BoxFit.cover,
          width: double.infinity,
          height: double.infinity,
          gaplessPlayback: true,
          filterQuality: FilterQuality.medium,
          excludeFromSemantics: true,
          frameBuilder: (_, child, frame, sync) => sync || frame != null ? child : const ColoredBox(color: Color(0xFF3A3A40), child: SizedBox.expand()),
          errorBuilder: (_, _, _) => const _Dunes(),
        ),
      );
    });
  }
}

/// "Klara Dunes": a procedural wallpaper of soft, layered silk ribbons in
/// warm sand fading to cool slate. Painted once and cached by the
/// RepaintBoundary, so glass surfaces blur a static layer.
class _Dunes extends StatelessWidget {
  const _Dunes();

  @override
  Widget build(BuildContext context) => const RepaintBoundary(
        child: CustomPaint(painter: _DunesPainter(), isComplex: true, child: SizedBox.expand()),
      );
}

class _DunesPainter extends CustomPainter {
  const _DunesPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    final rect = Offset.zero & size;

    canvas.drawRect(
      rect,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF6B4E38), Color(0xFF9C7F66), Color(0xFF5E5068), Color(0xFF3E4660)],
          stops: [0, 0.35, 0.7, 1],
        ).createShader(rect),
    );

    void glow(Offset c, double r, Color color) {
      canvas.drawCircle(
        c,
        r,
        Paint()
          ..shader = RadialGradient(colors: [color, color.withValues(alpha: 0)])
              .createShader(Rect.fromCircle(center: c, radius: r)),
      );
    }

    glow(Offset(w * 0.12, h * 0.42), w * 0.55, const Color(0xAAE2B77E));
    glow(Offset(w * 0.55, h * 0.18), w * 0.35, const Color(0x66F3E3CC));
    glow(Offset(w * 0.85, h * 0.85), w * 0.45, const Color(0x7790A4C8));

    // Ribbons, back to front.
    final ribbons = <(List<Offset>, Color, Color)>[
      (
        [Offset(-0.1, 0.95), Offset(0.30, 0.15), Offset(0.55, -0.05), Offset(1.1, 0.10)],
        const Color(0xFFF0E1CB),
        const Color(0x00B89A7C),
      ),
      (
        [Offset(-0.1, 1.05), Offset(0.35, 0.55), Offset(0.65, 0.20), Offset(1.1, 0.35)],
        const Color(0xFFE7D3BC),
        const Color(0x00846A70),
      ),
      (
        [Offset(0.15, 1.1), Offset(0.45, 0.70), Offset(0.80, 0.30), Offset(1.1, 0.45)],
        const Color(0xFFB7B2C4),
        const Color(0x004E5677),
      ),
      (
        [Offset(0.55, 1.1), Offset(0.75, 0.80), Offset(0.95, 0.55), Offset(1.1, 0.50)],
        const Color(0xFFD9DCE4),
        const Color(0x00616B85),
      ),
    ];

    for (final (pts, light, dark) in ribbons) {
      final p = [for (final o in pts) Offset(o.dx * w, o.dy * h)];
      final edge = Path()
        ..moveTo(p[0].dx, p[0].dy)
        ..cubicTo(p[1].dx, p[1].dy, p[2].dx, p[2].dy, p[3].dx, p[3].dy);
      final body = Path.from(edge)
        ..lineTo(w * 1.2, h * 1.2)
        ..lineTo(-w * 0.2, h * 1.2)
        ..close();
      final bounds = body.getBounds();

      // Soft shadow cast by the ribbon's lip.
      canvas.drawPath(
        edge.shift(const Offset(0, 14)),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 28
          ..color = const Color(0x33000000)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 22),
      );
      canvas.drawPath(
        body,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [light.withValues(alpha: 0.55), dark],
          ).createShader(bounds),
      );
      // Glossy rim.
      canvas.drawPath(
        edge,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 6
          ..color = const Color(0x40FFFFFF)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4),
      );
      canvas.drawPath(
        edge,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.4
          ..color = const Color(0xB3FFFFFF),
      );
    }
  }

  @override
  bool shouldRepaint(_DunesPainter oldDelegate) => false;
}
