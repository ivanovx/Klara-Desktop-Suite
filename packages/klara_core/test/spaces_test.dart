import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:klara_core/klara_core.dart';

void main() {
  SimulatedShell make() {
    final s = SimulatedShell(
      catalog: const [
        AppEntry(id: finderAppId, name: 'Finder', iconName: 'x', persistent: true),
        AppEntry(id: 'notes', name: 'Notes', iconName: 'x'),
      ],
      pinned: const [finderAppId],
      launchDelay: Duration.zero,
    );
    addTearDown(s.dispose);
    return s;
  }

  test('starts with two Spaces; new windows open on the current one', () {
    final s = make();
    expect(s.spaceCount, 2);
    s.switchSpace(1);
    final id = s.openWindow('notes', title: 'Hello');
    expect(s.windowById(id)!.space, 1);
    expect(s.windowById(id)!.title, 'Hello');
    expect(s.spaceWindows.map((w) => w.id), [id]);
    expect(s.focusedAppId, 'notes');
  });

  test('switching Spaces moves focus to that Space and closes Exposé', () {
    final s = make();
    s.switchSpace(1);
    s.openWindow('notes');
    s.requestExpose(null);
    s.switchSpace(0);
    expect(s.exposeActive, isFalse);
    expect(s.focusedAppId, finderAppId);
  });

  test('focusing a window on another Space jumps there', () {
    final s = make();
    final finder = s.windows.single.id;
    s.switchSpace(1);
    s.focusWindow(finder);
    expect(s.currentSpace, 0);
  });

  test('activating an app jumps to the Space of its window', () {
    final s = make();
    s.switchSpace(1);
    s.openWindow('notes');
    s.switchSpace(0);
    s.activate('notes');
    expect(s.currentSpace, 1);
    expect(s.focusedAppId, 'notes');
  });

  test('removing a Space moves its windows to the neighbour', () {
    final s = make();
    s.addSpace();
    s.switchSpace(2);
    final id = s.openWindow('notes');
    s.removeSpace(2);
    expect(s.spaceCount, 2);
    expect(s.windowById(id)!.space, 1);
    expect(s.currentSpace, 1);
  });

  test('moveWindowToSpace and the last Space cannot be removed', () {
    final s = make();
    final finder = s.windows.single.id;
    s.moveWindowToSpace(finder, 1);
    expect(s.windowById(finder)!.space, 1);
    expect(s.spaceWindows, isEmpty);
    s.removeSpace(0);
    s.removeSpace(0);
    expect(s.spaceCount, 1);
  });

  test('Exposé: app vs Mission Control', () {
    final s = make();
    s.requestExpose('notes');
    expect(s.exposeActive, isTrue);
    expect(s.exposedAppId, 'notes');
    s.requestExpose(null);
    expect(s.exposedAppId, isNull);
    expect(s.exposeActive, isTrue);
    s.dismissExpose();
    expect(s.exposeActive, isFalse);
  });

  test('in-process apps handle their menu actions first', () {
    final s = make();
    final got = <String>[];
    s.registerMenuHandler(finderAppId, (id) {
      got.add(id);
      return id == 'new_window';
    });
    final before = s.windows.length;
    s.performMenuAction(finderAppId, 'new_window');
    expect(got, ['new_window']);
    expect(s.windows.length, before);
  });

  test('focusDesktop makes Finder active without raising windows', () {
    final s = make();
    s.openWindow('notes');
    final order = s.windows.map((w) => w.id).toList();
    s.focusDesktop();
    expect(s.focusedAppId, finderAppId);
    expect(s.windows.map((w) => w.id).toList(), order);
  });

  test('file kinds and icons', () {
    expect(kindFor('a.PNG', false), FileKind.image);
    expect(kindFor('Tool.AppImage', false), FileKind.appImage);
    expect(kindFor('x', true), FileKind.folder);
    expect(iconNameFor(const FileEntry(path: '/a/b.json', name: 'b.json', isDir: false)), 'application-json');
    expect(iconNameFor(const FileEntry(path: '/a/Downloads', name: 'Downloads', isDir: true)), 'folder-download');
    expect(formatSize(1530000), '1.5 MB');
  });

  test('ancestors of a path', () {
    final p = MemoryFileProvider({});
    expect(p.ancestors('/home/user/docs'), ['/', '/home', '/home/user', '/home/user/docs']);
  });

  test('window rect stays put across Spaces', () {
    final s = make();
    final w = s.windows.single;
    s.moveWindowToSpace(w.id, 1);
    expect(s.windowById(w.id)!.rect, w.rect);
    expect(s.windowById(w.id)!.rect, isA<Rect>());
  });
}
