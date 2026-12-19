import 'dart:ui';

/// Draws frames, blocks and prompt arrows to fill the cell exactly. Glyphs
/// of a font leave gaps between lines as soon as the line height differs.
///
/// Returns false for characters the font has to draw.
bool paintBoxGlyph(Canvas canvas, Rect cell, int code, Color color) {
  if (code < 0x2500 || (code > 0x259f && (code < 0xe0b0 || code > 0xe0b3))) return false;
  final fill = Paint()
    ..color = color
    ..isAntiAlias = false;
  final w = cell.width, h = cell.height;
  final light = (h / 14).roundToDouble().clamp(1.0, 8.0);

  if (code >= 0xe0b0) {
    final right = code < 0xe0b2; // points right
    final a = right ? cell.left : cell.right, b = right ? cell.right : cell.left;
    final p = Path()
      ..moveTo(a, cell.top)
      ..lineTo(b, cell.center.dy)
      ..lineTo(a, cell.bottom);
    final solid = code.isEven;
    canvas.drawPath(
        solid ? (p..close()) : p,
        Paint()
          ..color = color
          ..style = solid ? PaintingStyle.fill : PaintingStyle.stroke
          ..strokeWidth = light);
    return true;
  }

  if (code >= 0x2580) {
    void part(double l, double t, double r, double b, [double opacity = 1]) => canvas.drawRect(
        Rect.fromLTRB(cell.left + (w * l).roundToDouble(), cell.top + (h * t).roundToDouble(), cell.left + (w * r).roundToDouble(), cell.top + (h * b).roundToDouble()),
        opacity == 1 ? fill : (Paint()..color = color.withValues(alpha: color.a * opacity)));
    switch (code) {
      case 0x2580:
        part(0, 0, 1, 0.5);
      case <= 0x2588:
        part(0, 1 - (code - 0x2580) / 8, 1, 1);
      case <= 0x258f:
        part(0, 0, (0x2590 - code) / 8, 1);
      case 0x2590:
        part(0.5, 0, 1, 1);
      case <= 0x2593:
        part(0, 0, 1, 1, (code - 0x2590) / 4);
      case 0x2594:
        part(0, 0, 1, 1 / 8);
      case 0x2595:
        part(7 / 8, 0, 1, 1);
      default:
        // Quadrants: upper left 1, upper right 2, lower left 4, lower right 8.
        final q = const [4, 8, 1, 13, 9, 7, 11, 2, 6, 14][code - 0x2596];
        if (q & 1 != 0) part(0, 0, 0.5, 0.5);
        if (q & 2 != 0) part(0.5, 0, 1, 0.5);
        if (q & 4 != 0) part(0, 0.5, 0.5, 1);
        if (q & 8 != 0) part(0.5, 0.5, 1, 1);
    }
    return true;
  }

  final cx = cell.left + (w / 2).floorToDouble(), cy = cell.top + (h / 2).floorToDouble();

  if (code >= 0x256d && code <= 0x2570) {
    final right = code == 0x256d || code == 0x2570, down = code <= 0x256e;
    final x = cx + light / 2, y = cy + light / 2;
    final r = (w / 2 < h / 2 ? w / 2 : h / 2) - light / 2;
    final ex = right ? cell.right : cell.left, ey = down ? cell.bottom : cell.top;
    canvas.drawPath(
        Path()
          ..moveTo(x, ey)
          ..lineTo(x, y + (down ? r : -r))
          ..quadraticBezierTo(x, y, x + (right ? r : -r), y)
          ..lineTo(ex, y),
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = light);
    return true;
  }

  final arms = _arms[code];
  if (arms == null) return false;
  final (l, r, u, d) = arms;
  if (l == 3 || r == 3 || u == 3 || d == 3) {
    // Two parallel lines; the inner one stops where a double arm leaves.
    final g = light; // half of the gap
    final x1 = cx - g, x2 = cx + g, y1 = cy - g, y2 = cy + g;
    void hLine(double from, double to, double y) => canvas.drawRect(Rect.fromLTRB(from, y, to, y + light), fill);
    void vLine(double from, double to, double x) => canvas.drawRect(Rect.fromLTRB(x, from, x + light, to), fill);
    if (l == 3) {
      hLine(cell.left, (u == 3 ? x1 : x2) + light, y1);
      hLine(cell.left, (d == 3 ? x1 : x2) + light, y2);
    }
    if (r == 3) {
      hLine(u == 3 ? x2 : x1, cell.right, y1);
      hLine(d == 3 ? x2 : x1, cell.right, y2);
    }
    if (u == 3) {
      vLine(cell.top, (l == 3 ? y1 : y2) + light, x1);
      vLine(cell.top, (r == 3 ? y1 : y2) + light, x2);
    }
    if (d == 3) {
      vLine(l == 3 ? y2 : y1, cell.bottom, x1);
      vLine(r == 3 ? y2 : y1, cell.bottom, x2);
    }
    return true;
  }
  double t(int weight) => weight == 2 ? light * 2 : light;
  if (l != 0) canvas.drawRect(Rect.fromLTRB(cell.left, cy, cx + light, cy + t(l)), fill);
  if (r != 0) canvas.drawRect(Rect.fromLTRB(cx, cy, cell.right, cy + t(r)), fill);
  if (u != 0) canvas.drawRect(Rect.fromLTRB(cx, cell.top, cx + t(u), cy + light), fill);
  if (d != 0) canvas.drawRect(Rect.fromLTRB(cx, cy, cx + t(d), cell.bottom), fill);
  return true;
}

/// Weight of the arms (left, right, up, down): 1 light, 2 heavy, 3 double.
const _arms = <int, (int, int, int, int)>{
  0x2500: (1, 1, 0, 0), 0x2501: (2, 2, 0, 0), 0x2502: (0, 0, 1, 1), 0x2503: (0, 0, 2, 2), //
  0x250c: (0, 1, 0, 1), 0x250f: (0, 2, 0, 2), 0x2510: (1, 0, 0, 1), 0x2513: (2, 0, 0, 2),
  0x2514: (0, 1, 1, 0), 0x2517: (0, 2, 2, 0), 0x2518: (1, 0, 1, 0), 0x251b: (2, 0, 2, 0),
  0x251c: (0, 1, 1, 1), 0x2523: (0, 2, 2, 2), 0x2524: (1, 0, 1, 1), 0x252b: (2, 0, 2, 2),
  0x252c: (1, 1, 0, 1), 0x2533: (2, 2, 0, 2), 0x2534: (1, 1, 1, 0), 0x253b: (2, 2, 2, 0),
  0x253c: (1, 1, 1, 1), 0x254b: (2, 2, 2, 2),
  0x2550: (3, 3, 0, 0), 0x2551: (0, 0, 3, 3), 0x2554: (0, 3, 0, 3), 0x2557: (3, 0, 0, 3),
  0x255a: (0, 3, 3, 0), 0x255d: (3, 0, 3, 0), 0x2560: (0, 3, 3, 3), 0x2563: (3, 0, 3, 3),
  0x2566: (3, 3, 0, 3), 0x2569: (3, 3, 3, 0), 0x256c: (3, 3, 3, 3),
  0x2574: (1, 0, 0, 0), 0x2575: (0, 0, 1, 0), 0x2576: (0, 1, 0, 0), 0x2577: (0, 0, 0, 1),
  0x2578: (2, 0, 0, 0), 0x2579: (0, 0, 2, 0), 0x257a: (0, 2, 0, 0), 0x257b: (0, 0, 0, 2),
};
