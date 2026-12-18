import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:klara_core/klara_core.dart';
import 'package:klara_ui/klara_ui.dart';

/// Icon of a file: a real thumbnail for images, else the theme icon of its
/// kind (folders get their place icon: Downloads, Documents…).
class FileIcon extends StatelessWidget {
  const FileIcon({super.key, required this.entry, required this.size, this.thumbnail = true});

  final FileEntry entry;
  final double size;

  /// Draw image files as thumbnails (off for tiny list icons).
  final bool thumbnail;

  static const _maxThumbBytes = 40 * 1000 * 1000;

  @override
  Widget build(BuildContext context) {
    final icon = AppIcon(iconName: iconNameFor(entry), size: size);
    if (!thumbnail || entry.kind != FileKind.image || entry.size > _maxThumbBytes) return icon;
    if (entry.extension == 'svg') {
      return SizedBox.square(
        dimension: size,
        child: SvgPicture.file(File(entry.path), fit: BoxFit.contain, placeholderBuilder: (_) => icon),
      );
    }
    final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1;
    return SizedBox.square(
      dimension: size,
      child: Center(
        child: Container(
          decoration: BoxDecoration(
            border: Border.all(color: const Color(0x33000000), width: 0.5),
            boxShadow: const [BoxShadow(color: Color(0x22000000), blurRadius: 3, offset: Offset(0, 1))],
          ),
          child: Image.file(
            File(entry.path),
            cacheWidth: math.max(16, (size * dpr).round()),
            fit: BoxFit.contain,
            filterQuality: FilterQuality.medium,
            gaplessPlayback: true,
            errorBuilder: (_, _, _) => icon,
            frameBuilder: (_, child, frame, sync) => frame == null && !sync ? icon : child,
          ),
        ),
      ),
    );
  }
}

/// Small toolbar glyphs drawn as vectors (crisp on any DPI and font).
enum Glyph { back, forward, icons, list, columns, gallery, chevron, close, search, more, eject }

class GlyphIcon extends StatelessWidget {
  const GlyphIcon(this.glyph, {super.key, this.size = 16, this.color = const Color(0xB3000000)});

  final Glyph glyph;
  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) =>
      CustomPaint(size: Size.square(size), painter: _GlyphPainter(glyph, color));
}

class _GlyphPainter extends CustomPainter {
  _GlyphPainter(this.glyph, this.color);

  final Glyph glyph;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width;
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = s / 11
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final fill = Paint()..color = color;
    RRect rr(double l, double t, double w, double h, [double r = 1.2]) =>
        RRect.fromLTRBR(l * s, t * s, (l + w) * s, (t + h) * s, Radius.circular(r));
    switch (glyph) {
      case Glyph.back:
      case Glyph.forward:
      case Glyph.chevron:
        final dir = glyph == Glyph.back ? -1.0 : 1.0;
        final k = glyph == Glyph.chevron ? 0.18 : 0.22;
        final cx = s / 2, cy = s / 2;
        canvas.drawPath(
          Path()
            ..moveTo(cx - dir * k * s, cy - 2 * k * s)
            ..lineTo(cx + dir * k * s, cy)
            ..lineTo(cx - dir * k * s, cy + 2 * k * s),
          stroke,
        );
      case Glyph.icons:
        for (final (x, y) in [(0.12, 0.12), (0.55, 0.12), (0.12, 0.55), (0.55, 0.55)]) {
          canvas.drawRRect(rr(x, y, 0.33, 0.33), fill);
        }
      case Glyph.list:
        for (final y in [0.22, 0.5, 0.78]) {
          canvas.drawCircle(Offset(0.15 * s, y * s), s / 16, fill);
          canvas.drawLine(Offset(0.32 * s, y * s), Offset(0.9 * s, y * s), stroke);
        }
      case Glyph.columns:
        canvas.drawRRect(rr(0.08, 0.15, 0.84, 0.7, 2), stroke);
        canvas.drawLine(Offset(0.36 * s, 0.15 * s), Offset(0.36 * s, 0.85 * s), stroke);
        canvas.drawLine(Offset(0.64 * s, 0.15 * s), Offset(0.64 * s, 0.85 * s), stroke);
      case Glyph.gallery:
        canvas.drawRRect(rr(0.1, 0.1, 0.8, 0.52, 2), stroke);
        for (final x in [0.1, 0.4, 0.7]) {
          canvas.drawRRect(rr(x, 0.72, 0.2, 0.16, 1), fill);
        }
      case Glyph.close:
        canvas.drawLine(Offset(0.28 * s, 0.28 * s), Offset(0.72 * s, 0.72 * s), stroke);
        canvas.drawLine(Offset(0.72 * s, 0.28 * s), Offset(0.28 * s, 0.72 * s), stroke);
      case Glyph.search:
        canvas.drawCircle(Offset(0.42 * s, 0.42 * s), 0.27 * s, stroke);
        canvas.drawLine(Offset(0.62 * s, 0.62 * s), Offset(0.86 * s, 0.86 * s), stroke);
      case Glyph.more:
        canvas.drawCircle(Offset(0.5 * s, 0.5 * s), 0.42 * s, stroke);
        for (final x in [0.3, 0.5, 0.7]) {
          canvas.drawCircle(Offset(x * s, 0.5 * s), s / 18, fill);
        }
      case Glyph.eject:
        canvas.drawPath(
          Path()
            ..moveTo(0.5 * s, 0.18 * s)
            ..lineTo(0.84 * s, 0.58 * s)
            ..lineTo(0.16 * s, 0.58 * s)
            ..close(),
          fill,
        );
        canvas.drawRRect(rr(0.16, 0.7, 0.68, 0.12, 1), fill);
    }
  }

  @override
  bool shouldRepaint(_GlyphPainter old) => old.glyph != glyph || old.color != color;
}

/// Short date like Finder's: "Today at 14:05", "12 Mar 2026 at 09:30".
String formatDate(DateTime? d, {DateTime? now}) {
  if (d == null) return '--';
  final n = now ?? DateTime.now();
  String two(int v) => v.toString().padLeft(2, '0');
  final time = '${two(d.hour)}:${two(d.minute)}';
  final day = DateTime(d.year, d.month, d.day);
  final today = DateTime(n.year, n.month, n.day);
  if (day == today) return 'Today at $time';
  if (day == today.subtract(const Duration(days: 1))) return 'Yesterday at $time';
  const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  return '${d.day} ${months[d.month - 1]} ${d.year} at $time';
}

/// Text style helper for Finder.
TextStyle finderText({double size = 13, FontWeight weight = FontWeight.w400, Color color = const Color(0xE0000000)}) =>
    KlaraTokens.text.copyWith(fontSize: size, fontWeight: weight, color: color);
