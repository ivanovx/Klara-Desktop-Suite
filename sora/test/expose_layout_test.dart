import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:sora/src/expose_layout.dart';

void main() {
  const area = Rect.fromLTWH(0, 0, 1400, 800);

  test('empty', () => expect(exposeLayout(const [], area), isEmpty));

  test('a small window is not scaled up and is centered', () {
    final r = exposeLayout(const [Rect.fromLTWH(10, 10, 400, 300)], area).single;
    expect(r.size, const Size(400, 300));
    expect(r.center, area.center);
  });

  test('results fit the area, keep aspect and never overlap', () {
    final wins = [
      for (var i = 0; i < 7; i++) Rect.fromLTWH(100.0 + i * 30, 80.0 + i * 30, 760, 470),
    ];
    final out = exposeLayout(wins, area);
    for (var i = 0; i < out.length; i++) {
      expect(area.inflate(0.5).contains(out[i].topLeft) && area.inflate(0.5).contains(out[i].bottomRight), isTrue);
      expect(out[i].width / out[i].height, closeTo(760 / 470, 1e-6));
      for (var j = i + 1; j < out.length; j++) {
        expect(out[i].overlaps(out[j]), isFalse, reason: '$i overlaps $j');
      }
    }
  });

  test('left-right order is kept for side by side windows', () {
    final out = exposeLayout(const [
      Rect.fromLTWH(900, 100, 800, 500),
      Rect.fromLTWH(0, 100, 800, 500),
    ], area);
    expect(out[1].left < out[0].left, isTrue);
  });

  test('more windows choose more rows', () {
    final wins = [for (var i = 0; i < 9; i++) const Rect.fromLTWH(0, 0, 800, 500)];
    final out = exposeLayout(wins, area);
    final rows = out.map((r) => r.top.round()).toSet();
    expect(rows.length, greaterThan(1));
  });
}
