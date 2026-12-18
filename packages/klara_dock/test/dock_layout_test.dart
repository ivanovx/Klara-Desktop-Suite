import 'package:flutter_test/flutter_test.dart';
import 'package:klara_dock/klara_dock.dart';

void main() {
  const m = DockMetrics();
  final kinds = [
    DockSlotKind.app,
    DockSlotKind.app,
    DockSlotKind.app,
    DockSlotKind.app,
    DockSlotKind.app,
    DockSlotKind.separator,
    DockSlotKind.minimized,
    DockSlotKind.trash,
  ];

  test('no hover gives the resting layout', () {
    final r = DockLayout.compute(kinds: kinds, metrics: m, pointerX: 100, hover: 0);
    expect(r.left, 0);
    expect(r.width, closeTo(DockLayout.baseWidth(kinds, m), 1e-9));
    expect(r.slots.every((s) => s.scale == 1), isTrue);
  });

  test('icon under the cursor gets max scale, separators never scale', () {
    final slot = m.iconSize + m.gap;
    final center2 = slot * 2 + slot / 2;
    final r = DockLayout.compute(kinds: kinds, metrics: m, pointerX: center2, hover: 1);
    expect(r.slots[2].scale, closeTo(m.maxScale, 1e-9));
    expect(r.slots[5].scale, 1);
    expect(r.slots[1].scale, lessThan(m.maxScale));
    expect(r.slots[1].scale, greaterThan(1));
  });

  test('point under the cursor stays fixed while magnifying', () {
    final base = DockLayout.baseWidth(kinds, m);
    for (final p in [5.0, 77.0, base / 2, base - 13]) {
      final r = DockLayout.compute(kinds: kinds, metrics: m, pointerX: p, hover: 1);
      final rest = DockLayout.compute(kinds: kinds, metrics: m, pointerX: null, hover: 0);
      // Which resting slot is under p, and how far into it?
      final i = rest.slots.indexWhere((s) => p >= s.left && p < s.right);
      final f = (p - rest.slots[i].left) / rest.slots[i].width;
      final mapped = r.slots[i].left + f * r.slots[i].width;
      expect(mapped, closeTo(p, 1e-6), reason: 'pointer $p');
    }
  });

  test('magnified Dock is wider and grows on both sides when centred', () {
    final base = DockLayout.baseWidth(kinds, m);
    final r = DockLayout.compute(kinds: kinds, metrics: m, pointerX: base / 2, hover: 1);
    expect(r.width, greaterThan(base));
    expect(r.left, lessThan(0));
    expect(r.right, greaterThan(base));
  });
}
