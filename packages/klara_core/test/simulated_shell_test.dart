import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:klara_core/klara_core.dart';

void main() {
  const screen = Size(1600, 1000);
  const work = Rect.fromLTRB(0, 30, 1600, 910);

  SimulatedShell make() {
    final s = SimulatedShell(
      catalog: const [AppEntry(id: finderAppId, name: 'Finder', iconName: 'x', persistent: true)],
      pinned: const [finderAppId],
    )..setScreen(screen, work);
    addTearDown(s.dispose);
    return s;
  }

  test('zoom fills the work area and restores the previous rect', () {
    final s = make();
    final w = s.windows.single;
    final before = w.rect;
    s.toggleZoom(w.id);
    expect(s.windows.single.rect, work);
    expect(s.windows.single.zoomed, isTrue);
    s.toggleZoom(w.id);
    expect(s.windows.single.rect, before);
    expect(s.windows.single.zoomed, isFalse);
    expect(s.windows.single.restoreRect, isNull);
  });

  test('fullscreen covers the screen and is reported as fullscreenWindow', () {
    final s = make();
    final w = s.windows.single;
    final before = w.rect;
    s.toggleFullscreen(w.id);
    expect(s.windows.single.rect, Offset.zero & screen);
    expect(s.fullscreenWindow?.id, w.id);
    s.toggleFullscreen(w.id);
    expect(s.windows.single.rect, before);
    expect(s.fullscreenWindow, isNull);
  });

  test('fullscreen from zoom returns to the un-zoomed rect', () {
    final s = make();
    final w = s.windows.single;
    final before = w.rect;
    s.toggleZoom(w.id);
    s.toggleFullscreen(w.id);
    s.toggleFullscreen(w.id);
    expect(s.windows.single.rect, before);
    expect(s.windows.single.zoomed, isFalse);
  });

  test('moving or resizing a zoomed window un-zooms it', () {
    final s = make();
    final id = s.windows.single.id;
    s.toggleZoom(id);
    s.moveWindow(id, const Offset(10, 10));
    expect(s.windows.single.zoomed, isFalse);
    s.toggleZoom(id);
    s.resizeWindow(id, const Rect.fromLTWH(100, 100, 500, 400));
    expect(s.windows.single.zoomed, isFalse);
    expect(s.windows.single.rect, const Rect.fromLTWH(100, 100, 500, 400));
  });

  test('a window cannot be dragged under the Pane', () {
    final s = make();
    final id = s.windows.single.id;
    s.moveWindow(id, const Offset(0, -2000));
    expect(s.windows.single.rect.top, work.top);
  });

  test('changing the screen refits zoomed windows', () {
    final s = make();
    final id = s.windows.single.id;
    s.toggleZoom(id);
    const work2 = Rect.fromLTRB(0, 30, 1200, 700);
    s.setScreen(const Size(1200, 800), work2);
    expect(s.windows.single.rect, work2);
  });
}
