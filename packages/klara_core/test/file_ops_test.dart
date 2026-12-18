import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:klara_core/klara_core.dart';

void main() {
  late Directory root;
  late FileOps ops;
  late String home;

  setUp(() {
    root = Directory.systemTemp.createTempSync('klara_ops_');
    home = '${root.path}/home';
    Directory('$home/Docs').createSync(recursive: true);
    File('$home/a.txt').writeAsStringSync('A');
    File('$home/Docs/b.txt').writeAsStringSync('B');
    ops = FileOps(trashDir: '${root.path}/Trash');
  });
  tearDown(() => root.deleteSync(recursive: true));

  bool exists(String p) => FileSystemEntity.typeSync(p) != FileSystemEntityType.notFound;

  test('unique names follow Finder', () {
    expect(FileOps.uniqueName(home, 'new.txt'), 'new.txt');
    expect(FileOps.uniqueName(home, 'a.txt'), 'a 2.txt');
    expect(FileOps.uniqueName(home, 'a.txt', copy: true), 'a copy.txt');
    File('$home/a copy.txt').createSync();
    expect(FileOps.uniqueName(home, 'a.txt', copy: true), 'a copy 2.txt');
    expect(FileOps.uniqueName(home, 'Docs', isDir: true), 'Docs 2');
  });

  test('new folder, rename and validation', () async {
    final f = await ops.newFolder(home);
    expect(FileOps.nameOf(f), 'untitled folder');
    expect(FileOps.nameOf(await ops.newFolder(home)), 'untitled folder 2');
    final r = await ops.rename(f, 'Projects');
    expect(r, '$home/Projects');
    expect(() => ops.rename(r, 'a.txt'), throwsA(isA<FileOpException>()));
    expect(() => ops.rename(r, 'x/y'), throwsA(isA<FileOpException>()));
  });

  test('copy keeps both on conflict, move into folder', () async {
    final c = await ops.copy(['$home/a.txt'], home);
    expect(c.single.to, '$home/a 2.txt');
    final m = await ops.move(['$home/a 2.txt'], '$home/Docs');
    expect(m.single.to, '$home/Docs/a 2.txt');
    expect(exists('$home/a 2.txt'), isFalse);
    // A folder can't go into itself.
    expect(() => ops.move(['$home/Docs'], '$home/Docs'), throwsA(isA<FileOpException>()));
  });

  test('conflict resolver: replace and stop', () async {
    File('$home/Docs/a.txt').writeAsStringSync('old');
    await ops.copy(['$home/a.txt'], '$home/Docs',
        onConflict: (n, d, isDir) async => (choice: ConflictChoice.replace, applyToAll: false));
    expect(File('$home/Docs/a.txt').readAsStringSync(), 'A');
    final none = await ops.copy(['$home/a.txt'], '$home/Docs',
        onConflict: (n, d, isDir) async => (choice: ConflictChoice.stop, applyToAll: false));
    expect(none, isEmpty);
  });

  test('duplicate copies folders recursively', () async {
    final d = await ops.duplicate(['$home/Docs']);
    expect(d.single.to, '$home/Docs copy');
    expect(File('$home/Docs copy/b.txt').readAsStringSync(), 'B');
  });

  test('trash writes trashinfo and puts back', () async {
    final recs = await ops.trash(['$home/a.txt', '$home/Docs']);
    expect(recs.length, 2);
    expect(exists('$home/a.txt'), isFalse);
    expect(exists('${root.path}/Trash/files/a.txt'), isTrue);
    final info = File('${root.path}/Trash/info/a.txt.trashinfo').readAsStringSync();
    expect(info, contains('Path=$home/a.txt'));
    expect(ops.trashIsEmpty(), isFalse);

    // Same name again gets a numbered slot.
    File('$home/a.txt').writeAsStringSync('A2');
    final second = await ops.trash(['$home/a.txt']);
    expect(FileOps.nameOf(second.single.trashed), 'a 2.txt');

    final rec = await ops.trashRecordOf('${root.path}/Trash/files/Docs');
    expect(rec!.original, '$home/Docs');
    await ops.putBack([rec]);
    expect(File('$home/Docs/b.txt').existsSync(), isTrue);
    expect(exists('${root.path}/Trash/info/Docs.trashinfo'), isFalse);

    await ops.emptyTrash();
    expect(ops.trashIsEmpty(), isTrue);
  });

  test('paths with spaces survive the trashinfo encoding', () async {
    File('$home/my file %.txt').writeAsStringSync('x');
    final rec = (await ops.trash(['$home/my file %.txt'])).single;
    final again = await ops.trashRecordOf(rec.trashed);
    expect(again!.original, '$home/my file %.txt');
  });

  test('compress and extract', () async {
    final zip = await ops.compress(['$home/Docs']);
    expect(FileOps.nameOf(zip), 'Docs.zip');
    await ops.trash(['$home/Docs']);
    final out = await ops.extract(zip);
    expect(File('$out/b.txt').readAsStringSync(), 'B');
  }, skip: Process.runSync('which', ['zip']).exitCode != 0);

  test('desktop entries and exec expansion', () {
    final app = parseDesktopEntry('ed.desktop', '/x/ed.desktop', '''
[Desktop Entry]
Type=Application
Name=Editor
Name[bg]=Редактор
Exec="/opt/my ed/ed" --new %F
Icon=accessories-text-editor
MimeType=text/plain;text/markdown;

[Desktop Action new]
Name=Other
''', locales: ['bg_BG', 'bg'])!;
    expect(app.name, 'Редактор');
    expect(app.mimeTypes, ['text/plain', 'text/markdown']);
    expect(expandExec(app, ['/a b', '/c']), [
      ['/opt/my ed/ed', '--new', '/a b', '/c'],
    ]);
    final single = parseDesktopEntry('v.desktop', '/v', '[Desktop Entry]\nName=V\nExec=v %u\n')!;
    expect(expandExec(single, ['/a', '/b']), [
      ['v', 'file:///a'],
      ['v', 'file:///b'],
    ]);
    expect(parseDesktopEntry('l', '/l', '[Desktop Entry]\nType=Link\nName=L\nExec=x\n'), isNull);
  });

  test('mime lookup and default apps', () {
    final share = Directory('${root.path}/share')..createSync();
    Directory('${share.path}/mime').createSync();
    File('${share.path}/mime/globs2').writeAsStringSync('50:text/markdown:*.md\n50:application/x-compressed-tar:*.tar.gz\n50:application/gzip:*.gz\n');
    File('${share.path}/mime/subclasses').writeAsStringSync('text/markdown text/plain\n');
    Directory('${share.path}/applications').createSync();
    File('${share.path}/applications/ed.desktop').writeAsStringSync('[Desktop Entry]\nName=Ed\nExec=ed %f\nMimeType=text/plain;\n');
    File('${share.path}/applications/md.desktop').writeAsStringSync('[Desktop Entry]\nName=Md\nExec=md %f\nMimeType=text/markdown;\n');
    final apps = DesktopApps(environment: {'HOME': home, 'XDG_DATA_HOME': '${root.path}/none', 'XDG_DATA_DIRS': share.path, 'XDG_CONFIG_HOME': '${root.path}/cfg'});
    expect(apps.mimeTypeOf('/x/readme.MD'), 'text/markdown');
    expect(apps.mimeTypeOf('/x/a.tar.gz'), 'application/x-compressed-tar');
    expect(apps.appsFor('text/markdown').map((a) => a.name), ['Md', 'Ed']);
    expect(apps.mimeTypeOf('$home/a.txt'), 'text/plain'); // sniffed as text
  });
}
