import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/animation.dart';
import 'package:flutter/rendering.dart';

/// Genie minimize: warps a snapshot of the window into a Dock tile.
///
/// The image is drawn as a strip mesh. For each row (v = 0 top … 1 bottom):
/// * vertical slide – the row moves from its place in the window to its
///   place in the target; lower rows start earlier, so the bottom leads;
/// * funnel – the row's width shrinks toward the target's width depending
///   on how far down the funnel (window top → target top) the row is, and
///   the funnel closes during the first ~45% of the animation.
///
/// progress 0 = window as-is, 1 = fully inside the target.
class GeniePainter extends CustomPainter {
  GeniePainter({
    required this.image,
    required this.from,
    required this.to,
    required this.progress,
  }) : super(repaint: progress);

  final ui.Image image;
  final Rect from;
  final Rect Function() to; // re-read each frame: the Dock tile may move
  final Animation<double> progress;

  static const int rows = 48;

  static double _smooth(double e) => e * e * (3 - 2 * e);

  /// Mesh positions for a given progress; exposed for tests.
  static List<Offset> mesh(Rect from, Rect to, double p) {
    p = p.clamp(0.0, 1.0);
    final pinch = Curves.easeInOut.transform((p / 0.45).clamp(0.0, 1.0));
    final funnel = to.top - from.top;
    final out = <Offset>[];
    for (var i = 0; i <= rows; i++) {
      final v = i / rows;
      final s = Curves.easeInOut.transform(((p - 0.10 - 0.25 * (1 - v)) / 0.65).clamp(0.0, 1.0));
      final y = ui.lerpDouble(from.top + v * from.height, to.top + v * to.height, s)!;
      final e = funnel <= 0 ? 1.0 : ((y - from.top) / funnel).clamp(0.0, 1.0);
      final w = math.max(pinch * _smooth(e), s);
      out
        ..add(Offset(ui.lerpDouble(from.left, to.left, w)!, y))
        ..add(Offset(ui.lerpDouble(from.right, to.right, w)!, y));
    }
    return out;
  }

  /// Columns per row: a trapezoid split into only two triangles skews the
  /// texture visibly; narrower cells keep text straight.
  static const int cols = 12;

  @override
  void paint(Canvas canvas, Size size) {
    final p = progress.value;
    final edges = mesh(from, to(), p);
    final iw = image.width.toDouble(), ih = image.height.toDouble();
    final positions = <Offset>[];
    final tex = <Offset>[];
    for (var i = 0; i <= rows; i++) {
      final l = edges[i * 2], r = edges[i * 2 + 1];
      for (var j = 0; j <= cols; j++) {
        final u = j / cols;
        positions.add(Offset.lerp(l, r, u)!);
        tex.add(Offset(iw * u, ih * i / rows));
      }
    }
    const stride = cols + 1;
    final indices = Uint16List(rows * cols * 6);
    var k = 0;
    for (var i = 0; i < rows; i++) {
      for (var j = 0; j < cols; j++) {
        final a = i * stride + j, b = a + 1, c = a + stride, d = c + 1;
        indices.setAll(k, [a, b, c, b, d, c]);
        k += 6;
      }
    }
    final vertices = ui.Vertices(
      ui.VertexMode.triangles,
      positions,
      textureCoordinates: tex,
      indices: indices,
    );
    final paint = Paint()
      ..shader = ImageShader(image, TileMode.clamp, TileMode.clamp, Matrix4.identity().storage)
      ..filterQuality = FilterQuality.medium
      ..color = Color.fromRGBO(0, 0, 0, 1 - 0.25 * Curves.easeIn.transform(p.clamp(0.0, 1.0)));
    canvas.drawVertices(vertices, BlendMode.srcOver, paint);
    vertices.dispose();
  }

  @override
  bool shouldRepaint(GeniePainter old) => old.image != image || old.from != from;
}
