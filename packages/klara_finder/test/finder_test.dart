import 'dart:io';
import 'dart:ui';
import 'package:flutter_test/flutter_test.dart';
import 'package:klara_core/klara_core.dart';
import 'package:klara_finder/klara_finder.dart';

FileEntry f(String path, {bool dir = false, int size = 0}) =>
    FileEntry(path: path, name: path.substring(path.lastIndexOf('/') + 1), isDir: dir, size: size);

final noApps = DesktopApps(environment: const {'HOME': '/nonexistent', 'XDG_DATA_DIRS': '/nonexistent', 'XDG_CONFIG_HOME': '/nonexistent'});

void main() {
  final tree = {
    '/home/home': [f('/home/home/Docs', dir: true), f('/home/home/a.txt'), f('/home/home/b 10.png'), f('/home/home/b 2.png')],
    '/home/home/Docs': [f('/home/home/Docs/x.md'), f('/home/home/Docs/Sub', dir: true)],
    '/home/home/Docs/Sub': [f('/home/home/Docs/Sub/deep.txt')],
    '/home/desktop': [f('/home/desktop/note.txt'), f('/home/desktop/Folder', dir: true)],
    '/home/downloads': <FileEntry>[],
  };

  Future<void> settle() => Future<void>.delayed(Duration.zero);

  test('natural sort', () {
    expect(naturalCompare('b 2.png', 'b 10.png'), lessThan(0));
    final sorted = sortEntries(tree['/home/home']!, FinderSort.name).map((e) => e.name);
    expect(sorted, ['a.txt', 'b 2.png', 'b 10.png', 'Docs']);
  });

  test('navigation keeps back / forward history', () async {
    final s = FinderWindowState(MemoryFileProvider(tree), '/home/home');
    addTearDown(s.dispose);
    await settle();
    expect(s.entries.length, 4);
    s.go('/home/home/Docs');
    await settle();
    expect(s.canGoBack, isTrue);
    s.goBack();
    expect(s.path, '/home/home');
    // Coming back selects the folder we came from.
    expect(s.selectedEntries.single.name, 'Docs');
    s.goForward();
    expect(s.path, '/home/home/Docs');
    s.goUp();
    expect(s.path, '/home/home');
  });

  test('click, toggle and range selection', () async {
    final s = FinderWindowState(MemoryFileProvider(tree), '/home/home');
    addTearDown(s.dispose);
    await settle();
    final e = s.entries; // a, b2, b10, Docs
    s.click(e[0]);
    s.click(e[2], range: true);
    expect(s.selection.paths.length, 3);
    s.click(e[1], toggle: true);
    expect(s.selection.paths.length, 2);
    s.click(e[3]);
    expect(s.selectedEntries.single, e[3]);
  });

  test('icons view arrows move by row', () async {
    final s = FinderWindowState(MemoryFileProvider(tree), '/home/home');
    addTearDown(s.dispose);
    await settle();
    s.gridColumns = 2;
    s.arrow(dx: 1); // nothing selected → first
    expect(s.selectedEntries.single.name, 'a.txt');
    s.arrow(dy: 1);
    expect(s.selectedEntries.single.name, 'b 10.png');
  });

  test('columns view opens folders to the right', () async {
    final s = FinderWindowState(MemoryFileProvider(tree), '/home/home', mode: FinderViewMode.columns);
    addTearDown(s.dispose);
    await settle();
    final docs = s.entries.firstWhere((e) => e.isDir);
    s.columnSelect(0, docs);
    await settle();
    expect(s.columns, ['/home/home', '/home/home/Docs']);
    final sub = s.listOf('/home/home/Docs').firstWhere((e) => e.isDir);
    s.columnSelect(1, sub);
    await settle();
    expect(s.columns.length, 3);
    // Choosing something else in the first column drops deeper columns.
    s.columnSelect(0, s.entries.first);
    expect(s.columns, ['/home/home']);
  });

  test('leaving Columns drops selections from deeper folders', () async {
    final s = FinderWindowState(MemoryFileProvider(tree), '/home/home', mode: FinderViewMode.columns);
    addTearDown(s.dispose);
    await settle();
    s.columnSelect(0, s.entries.firstWhere((e) => e.isDir));
    await settle();
    s.columnSelect(1, s.listOf('/home/home/Docs').first);
    s.setMode(FinderViewMode.gallery);
    await settle();
    expect(s.selectedEntries.single, s.entries.first);
    expect(s.selection.paths.length, 1);
  });

  group('service', () {
    late SimulatedShell shell;
    late FinderService finder;

    setUp(() {
      shell = SimulatedShell(
        catalog: const [AppEntry(id: finderAppId, name: 'Finder', iconName: 'x', persistent: true)],
        pinned: const [finderAppId],
      );
      finder = FinderService(
        shell: shell,
        files: MemoryFileProvider(tree),
        ops: FileOps(trashDir: '${Directory.systemTemp.path}/klara_test_trash_$pid'),
        apps: noApps,
      );
    });
    tearDown(() {
      finder.dispose();
      shell.dispose();
    });

    test('openPlace opens a titled Finder window', () async {
      final id = finder.openPlace(Place.downloads);
      await settle();
      expect(shell.windowById(id)!.title, 'Downloads');
      finder.stateFor(id).go('/home/home/Docs');
      expect(shell.windowById(id)!.title, 'Docs');
    });

    test('Finder menus switch the view of the front window', () async {
      final id = finder.openPlace(Place.home);
      shell.performMenuAction(finderAppId, 'view_list');
      expect(finder.stateFor(id).mode, FinderViewMode.list);
      shell.performMenuAction(finderAppId, 'go_desktop');
      expect(finder.stateFor(id).path, '/home/desktop');
    });

    test('desktop lists the Desktop folder; opening a file shows Quick Look', () async {
      await settle();
      expect(finder.desktop.entries.map((e) => e.name), ['Folder', 'note.txt']);
      final note = finder.desktop.entries.last;
      await finder.openEntry(note, siblings: finder.desktop.entries);
      expect(finder.quickLook!.current, note);
      finder.stepQuickLook(1);
      expect(finder.quickLook!.current.name, 'Folder');
      finder.closeQuickLook();
      expect(finder.quickLook, isNull);
    });

    test('closed windows drop their state', () async {
      final id = finder.openPlace(Place.home);
      final s = finder.stateFor(id);
      shell.closeWindow(id);
      expect(finder.stateFor(id), isNot(same(s)));
    });

    test('desktop click makes Finder active and the desktop the key target', () {
      finder.activateDesktop();
      expect(shell.focusedAppId, finderAppId);
      expect(finder.desktopActive, isTrue);
      expect(finder.activeWindow, isNull);
    });
  });

  test('desktop grid fills columns from the top right', () {
    const grid = DesktopGrid(Rect.fromLTWH(0, 0, 1000, 312));
    expect(grid.rows, 3);
    expect(grid.slot(0), const Offset(900, 0));
    expect(grid.slot(3), const Offset(800, 0));
    expect(grid.snap(const Offset(790, 110)), const Offset(800, 104));
    final pos = grid.layout([f('/a'), f('/b')], {'/a': const Offset(900, 0)});
    expect(pos['/b'], const Offset(900, 104));
  });
}
