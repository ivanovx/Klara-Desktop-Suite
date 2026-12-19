import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:klara_core/klara_core.dart';
import 'package:klara_finder/klara_finder.dart';

/// Finder operations end to end on a real temporary home folder.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late String home;
  late SimulatedShell shell;
  late FinderService finder;

  // The system clipboard is not available in tests.
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(SystemChannels.platform, (call) async => null);

  setUp(() {
    root = Directory.systemTemp.createTempSync('klara_finder_');
    home = '${root.path}/home';
    for (final d in ['Desktop', 'Documents', 'Downloads']) {
      Directory('$home/$d').createSync(recursive: true);
    }
    File('$home/Documents/report.txt').writeAsStringSync('hello');
    shell = SimulatedShell(catalog: const [AppEntry(id: finderAppId, name: 'Finder', iconName: 'folder', persistent: true)], pinned: const [finderAppId]);
    finder = FinderService(
      shell: shell,
      files: LocalFileProvider(home: home, environment: {'HOME': home, 'XDG_CONFIG_HOME': '${root.path}/cfg'}),
      ops: FileOps(trashDir: '${root.path}/Trash'),
      apps: DesktopApps(environment: {'HOME': home, 'XDG_DATA_DIRS': '${root.path}/none', 'XDG_CONFIG_HOME': '${root.path}/cfg', 'XDG_DATA_HOME': '${root.path}/none'}),
    );
  });

  tearDown(() {
    finder.dispose();
    shell.dispose();
    root.deleteSync(recursive: true);
  });

  bool exists(String p) => FileSystemEntity.typeSync(p) != FileSystemEntityType.notFound;
  Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 50));

  FileEntry entry(String path) => FileEntry(path: path, name: path.split('/').last, isDir: FileSystemEntity.isDirectorySync(path));

  test('new folder starts renaming; rename and undo', () async {
    final id = finder.openFolder('$home/Documents');
    final s = finder.stateFor(id);
    await settle();
    await finder.newFolder('$home/Documents');
    for (var i = 0; i < 100 && s.renaming == null; i++) {
      await settle();
    }
    expect(exists('$home/Documents/untitled folder'), isTrue);
    expect(s.renaming, '$home/Documents/untitled folder');
    expect(await finder.rename(entry('$home/Documents/untitled folder'), 'Work'), isTrue);
    expect(exists('$home/Documents/Work'), isTrue);
    await finder.undo();
    expect(exists('$home/Documents/untitled folder'), isTrue);
    await finder.redo();
    expect(exists('$home/Documents/Work'), isTrue);
  });

  test('copy / paste keeps both, cut / paste moves', () async {
    finder.copyItems([entry('$home/Documents/report.txt')]);
    await finder.paste('$home/Documents');
    expect(exists('$home/Documents/report copy.txt'), isTrue);
    finder.copyItems([entry('$home/Documents/report copy.txt')], cut: true);
    await finder.paste('$home/Desktop');
    expect(exists('$home/Desktop/report copy.txt'), isTrue);
    expect(exists('$home/Documents/report copy.txt'), isFalse);
    await finder.undo(); // move back
    expect(exists('$home/Documents/report copy.txt'), isTrue);
  });

  test('drag-drop moves; Trash and undo puts back', () async {
    await finder.drop(['$home/Documents/report.txt'], '$home/Downloads');
    expect(exists('$home/Downloads/report.txt'), isTrue);
    await finder.moveToTrash([entry('$home/Downloads/report.txt')]);
    expect(exists('${root.path}/Trash/files/report.txt'), isTrue);
    expect(finder.trashFull.value, isTrue);
    await finder.undo();
    expect(exists('$home/Downloads/report.txt'), isTrue);
    // Dropping on the Trash place trashes.
    await finder.drop(['$home/Downloads/report.txt'], finder.ops.trashFiles);
    expect(exists('$home/Downloads/report.txt'), isFalse);
    await finder.putBack([entry('${root.path}/Trash/files/report.txt')]);
    expect(exists('$home/Downloads/report.txt'), isTrue);
  });

  test('conflicts ask: Replace', () async {
    File('$home/Downloads/report.txt').writeAsStringSync('old');
    final done = finder.drop(['$home/Documents/report.txt'], '$home/Downloads', copy: true);
    await settle();
    final d = finder.dialog!;
    expect(d.buttons, ['Stop', 'Keep Both', 'Replace']);
    d.answer(2);
    await done;
    expect(File('$home/Downloads/report.txt').readAsStringSync(), 'hello');
    expect(exists('$home/Documents/report.txt'), isTrue); // copy kept the original
  });

  test('empty trash asks first', () async {
    await finder.moveToTrash([entry('$home/Documents/report.txt')]);
    final done = finder.emptyTrash();
    await settle();
    finder.dialog!.answer(1);
    await done;
    expect(finder.ops.trashIsEmpty(), isTrue);
  });

  test('context menu adapts to Trash and selection', () {
    final items = finder.contextMenu([entry('$home/Documents/report.txt')], '$home/Documents');
    final ids = [for (final i in items) if (i is MenuAction) i.id];
    expect(ids, containsAll(['open', 'move_to_trash', 'rename', 'duplicate', 'copy', 'get_info']));
    final bg = [for (final i in finder.contextMenu(const [], '$home/Documents')) if (i is MenuAction) i.id];
    expect(bg, containsAll(['new_folder', 'paste', 'get_info']));
    final trash = [for (final i in finder.contextMenu(const [], finder.ops.trashFiles)) if (i is MenuAction) i.id];
    expect(trash, contains('empty_trash'));
  });

  test('search finds items below the folder', () async {
    Directory('$home/Documents/deep/er').createSync(recursive: true);
    File('$home/Documents/deep/er/Report-final.md').writeAsStringSync('x');
    final s = finder.stateFor(finder.openFolder('$home/Documents'));
    s.search('report');
    for (var i = 0; i < 500 && s.searching; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(s.entries.map((e) => e.name).toSet(), {'report.txt', 'Report-final.md'});
    s.search('');
    expect(s.isSearching, isFalse);
  });
}
