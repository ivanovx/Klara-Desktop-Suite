import 'dart:math' as math;
import 'dart:ui';

/// Where each window goes when spread out by Exposé / Mission Control.
///
/// Windows keep their aspect ratio and their rough spatial order (top rows
/// stay on top, left stays left), are never scaled up, and the row count is
/// chosen so the windows end up as large as possible. Returns one rect per
/// input rect, in input order.
List<Rect> exposeLayout(List<Rect> windows, Rect area, {double gap = 28}) {
  final n = windows.length;
  if (n == 0) return const [];

  // Spatial order: by vertical center, then horizontal within each row.
  final order = List<int>.generate(n, (i) => i)
    ..sort((a, b) {
      final dy = windows[a].center.dy.compareTo(windows[b].center.dy);
      return dy != 0 ? dy : windows[a].center.dx.compareTo(windows[b].center.dx);
    });

  List<List<int>> split(int rows) {
    final perRow = (n / rows).ceil();
    final out = <List<int>>[];
    for (var i = 0; i < n; i += perRow) {
      final row = order.sublist(i, math.min(n, i + perRow))
        ..sort((a, b) => windows[a].center.dx.compareTo(windows[b].center.dx));
      out.add(row);
    }
    return out;
  }

  double scaleFor(List<List<int>> rows) {
    // Common scale so that every row fits the width and all rows the height.
    var s = 1.0;
    for (final row in rows) {
      final w = row.fold<double>(0, (sum, i) => sum + windows[i].width);
      final avail = area.width - gap * (row.length + 1);
      if (w > 0) s = math.min(s, avail / w);
    }
    final h = rows.fold<double>(0, (sum, row) => sum + row.map((i) => windows[i].height).reduce(math.max));
    final availH = area.height - gap * (rows.length + 1);
    if (h > 0) s = math.min(s, availH / h);
    return math.max(s, 0.02);
  }

  var best = split(1);
  var bestScale = scaleFor(best);
  for (var r = 2; r <= n; r++) {
    final rows = split(r);
    if (rows.length != r) continue;
    final s = scaleFor(rows);
    if (s > bestScale + 1e-6) {
      best = rows;
      bestScale = s;
    }
  }

  final s = bestScale;
  final rowHeights = [for (final row in best) row.map((i) => windows[i].height * s).reduce(math.max)];
  final totalH = rowHeights.fold<double>(0, (a, b) => a + b) + gap * (best.length - 1);
  var y = area.top + (area.height - totalH) / 2;
  final out = List<Rect>.filled(n, Rect.zero);
  for (var r = 0; r < best.length; r++) {
    final row = best[r];
    final rowW = row.fold<double>(0, (sum, i) => sum + windows[i].width * s) + gap * (row.length - 1);
    var x = area.left + (area.width - rowW) / 2;
    for (final i in row) {
      final w = windows[i].width * s;
      final h = windows[i].height * s;
      out[i] = Rect.fromLTWH(x, y + (rowHeights[r] - h) / 2, w, h);
      x += w + gap;
    }
    y += rowHeights[r] + gap;
  }
  return out;
}
