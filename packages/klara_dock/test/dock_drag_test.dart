import 'package:flutter/widgets.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:klara_core/klara_core.dart';
import 'package:klara_dock/klara_dock.dart';

const _apps = [
  AppEntry(id: finderAppId, name: 'Finder', iconName: 'x', persistent: true),
  AppEntry(id: 'a', name: 'A', iconName: 'x'),
  AppEntry(id: 'b', name: 'B', iconName: 'x'),
  AppEntry(id: 'c', name: 'C', iconName: 'x'),
  AppEntry(id: 'd', name: 'D', iconName: 'x'),
  AppEntry(id: 'e', name: 'E', iconName: 'x'),
];

Future<SimulatedShell> _pump(WidgetTester tester) async {
  // SVG assets do not exist in package tests; ignore those load errors.
  final old = FlutterError.onError;
  FlutterError.onError = (d) {
    if (d.toString().contains('Unable to load asset')) return;
    old?.call(d);
  };
  addTearDown(() => FlutterError.onError = old);

  tester.view.physicalSize = const Size(1200, 400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  final shell = SimulatedShell(catalog: _apps, pinned: ['finder', 'a', 'b', 'c', 'd', 'e']);
  addTearDown(shell.dispose);
  await tester.pumpWidget(Directionality(
    textDirection: TextDirection.ltr,
    child: Overlay(initialEntries: [
      OverlayEntry(
        builder: (_) => Stack(children: [
          Positioned(left: 0, right: 0, bottom: 0, child: Dock(controller: shell, folders: const [])),
        ]),
      ),
    ]),
  ));
  return shell;
}

/// Centre of pinned icon [index] at rest (no hover), in global coordinates.
Offset _iconCenter(int index) {
  const m = DockMetrics();
  // 6 apps + separator + trash
  final base = 7 * (m.iconSize + m.gap) + m.separatorWidth;
  final left = (1200 - base) / 2;
  final x = left + index * (m.iconSize + m.gap) + (m.iconSize + m.gap) / 2;
  final y = 400 - m.bottomMargin - m.padding - m.iconSize / 2;
  return Offset(x, y);
}

void main() {
  testWidgets('dragging an icon right reorders to where it is dropped', (tester) async {
    final shell = await _pump(tester);
    final start = _iconCenter(1); // 'a'
    final target = _iconCenter(3).translate(20, 0); // past the middle of 'c'
    final g = await tester.startGesture(start, kind: PointerDeviceKind.mouse);
    await tester.pump();
    const steps = 20;
    for (var i = 1; i <= steps; i++) {
      await g.moveTo(Offset.lerp(start, target, i / steps)!);
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tester.pump(const Duration(milliseconds: 300));
    // The floating icon must sit under the pointer.
    final icon = tester.getRect(find.byKey(const ValueKey('dock-drag-icon')));
    expect((icon.topCenter.dx - target.dx).abs(), lessThan(1));
    final midDrag = [...shell.pinnedAppIds];
    await g.up();
    await tester.pumpAndSettle();
    expect(shell.pinnedAppIds, midDrag, reason: 'releasing must not reorder again');
    expect(shell.pinnedAppIds, ['finder', 'b', 'c', 'a', 'd', 'e']);
  });

  testWidgets('dragging an icon up out of the Dock removes it', (tester) async {
    final shell = await _pump(tester);
    final start = _iconCenter(2); // 'b'
    final g = await tester.startGesture(start, kind: PointerDeviceKind.mouse);
    await tester.pump();
    for (var i = 1; i <= 20; i++) {
      await g.moveTo(start.translate(0, -12.0 * i));
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(find.text('Remove'), findsOneWidget);
    await g.up();
    await tester.pumpAndSettle();
    expect(shell.pinnedAppIds, ['finder', 'a', 'c', 'd', 'e']);
  });

  testWidgets('Finder cannot be dragged out', (tester) async {
    final shell = await _pump(tester);
    final start = _iconCenter(0);
    final g = await tester.startGesture(start, kind: PointerDeviceKind.mouse);
    await tester.pump();
    for (var i = 1; i <= 20; i++) {
      await g.moveTo(start.translate(0, -12.0 * i));
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(find.text('Remove'), findsNothing);
    await g.up();
    await tester.pumpAndSettle();
    expect(shell.pinnedAppIds.first, finderAppId);
    expect(shell.pinnedAppIds.length, 6);
  });
}
