import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import 'glass_area.dart';
import 'glass_settings.dart';

/// A Liquid Glass panel: blurred backdrop, soft tint and a specular rim.
///
/// Phase 1 uses `BackdropFilter`; the plan is to move to a custom Impeller
/// fragment shader sampling a cached wallpaper (see docs/ARCHITECTURE.md).
class GlassSurface extends StatelessWidget {
  const GlassSurface({
    super.key,
    required this.child,
    this.borderRadius = const BorderRadius.all(Radius.circular(16)),
    this.blurSigma = 24,
    this.tint,
    this.padding,
    this.elevation = 1,
  });

  final Widget child;
  final BorderRadius borderRadius;
  final double blurSigma;
  final Color? tint;
  final EdgeInsetsGeometry? padding;

  /// 0 disables the drop shadow.
  final double elevation;

  @override
  Widget build(BuildContext context) {
    final s = GlassSettings.of(context);
    final base = tint ?? (s.dark ? const Color(0xFF242428) : const Color(0xFFF2F2F5));
    final shadows = elevation <= 0
        ? null
        : [
            BoxShadow(
              color: const Color(0xFF000000).withValues(alpha: 0.12 * elevation),
              blurRadius: 24 * elevation,
              offset: Offset(0, 8 * elevation),
            ),
          ];
    final content = Padding(padding: padding ?? EdgeInsets.zero, child: child);

    if (s.reduceTransparency) {
      return DecoratedBox(
        decoration: BoxDecoration(
          color: base,
          borderRadius: borderRadius,
          boxShadow: shadows,
          border: Border.all(
            color: (s.dark ? const Color(0xFFFFFFFF) : const Color(0xFF000000))
                .withValues(alpha: 0.10),
            width: 0.5,
          ),
        ),
        child: content,
      );
    }

    final alpha = (0.22 + (1 - s.transparency) * 0.68).clamp(0.0, 1.0);
    return DecoratedBox(
      decoration: BoxDecoration(borderRadius: borderRadius, boxShadow: shadows),
      child: ClipRRect(
        borderRadius: borderRadius,
        child: GlassArea(
          child: BackdropFilter(
            filter: ui.ImageFilter.blur(sigmaX: blurSigma, sigmaY: blurSigma),
            child: CustomPaint(
              foregroundPainter: _RimPainter(borderRadius: borderRadius, dark: s.dark),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      base.withValues(alpha: (alpha + 0.10).clamp(0.0, 1.0)),
                      base.withValues(alpha: alpha),
                    ],
                  ),
                ),
                child: content,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Thin light edge, brighter where "light" hits the glass (top-left).
class _RimPainter extends CustomPainter {
  _RimPainter({required this.borderRadius, required this.dark});

  final BorderRadius borderRadius;
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final rrect = borderRadius.toRRect(rect).deflate(0.5);
    const white = Color(0xFFFFFFFF);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [
          white.withValues(alpha: dark ? 0.32 : 0.80),
          white.withValues(alpha: dark ? 0.06 : 0.20),
          white.withValues(alpha: dark ? 0.16 : 0.50),
        ],
        stops: const [0, 0.5, 1],
      ).createShader(rect);
    canvas.drawRRect(rrect, paint);
  }

  @override
  bool shouldRepaint(_RimPainter old) => old.dark != dark || old.borderRadius != borderRadius;
}
