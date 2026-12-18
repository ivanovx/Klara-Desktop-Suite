import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sora/src/genie.dart';

void main() {
  const from = Rect.fromLTWH(200, 100, 800, 500);
  const to = Rect.fromLTWH(900, 820, 60, 60);

  test('progress 0 is the window, progress 1 is the Dock tile', () {
    final start = GeniePainter.mesh(from, to, 0);
    expect(start.first, from.topLeft);
    expect(start.last, from.bottomRight);
    final end = GeniePainter.mesh(from, to, 1);
    expect(end.first, to.topLeft);
    expect(end.last, to.bottomRight);
  });

  test('bottom leads: mid-way the bottom edge is closer to the target than the top', () {
    final mid = GeniePainter.mesh(from, to, 0.5);
    final topRow = mid.first.dy - from.top;
    final bottomRow = mid.last.dy - from.bottom;
    expect(bottomRow / (to.bottom - from.bottom), greaterThan(topRow / (to.top - from.top)));
    // and it is narrower at the bottom (funnel)
    final topWidth = mid[1].dx - mid[0].dx;
    final bottomWidth = mid.last.dx - mid[mid.length - 2].dx;
    expect(bottomWidth, lessThan(topWidth));
  });

  test('rows stay ordered top to bottom (mesh never folds)', () {
    for (final p in [0.1, 0.3, 0.5, 0.7, 0.9]) {
      final m = GeniePainter.mesh(from, to, p);
      for (var i = 2; i < m.length; i += 2) {
        expect(m[i].dy, greaterThanOrEqualTo(m[i - 2].dy - 1e-9), reason: 'p=$p row ${i ~/ 2}');
      }
    }
  });
}
