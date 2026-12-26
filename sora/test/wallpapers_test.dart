import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sora/src/session/wallpaper_page.dart';
import 'package:sora/src/wallpapers.dart';

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('klara_wp_'));
  tearDown(() => dir.deleteSync(recursive: true));

  Wallpapers make({String chosen = '', List<String>? saved}) => Wallpapers(folders: ['${dir.path}/none', dir.path], chosen: chosen, onChosen: (id) => saved?.add(id));

  test('finds pictures only, named after who took them', () {
    for (final f in ['markus-spiske-VrwbS6lCTpY-unsplash.jpg', 'markus-spiske-hpt8vCxXtSo-unsplash.jpg', 'my_dog.PNG', 'notes.txt']) {
      File('${dir.path}/$f').createSync();
    }
    final w = make(chosen: 'gone.jpg');
    expect(w.choices.map((c) => c.name), ['Klara Dunes', 'Markus Spiske', 'Markus Spiske 2', 'My Dog']);
    expect(w.current.id, '');
    w.dispose();
  });

  test('the text of the Pane follows the part that shows at the top', () {
    // 16 wide, 40 high: rows 15..25 show. White above them, black in them.
    final d = ByteData(16 * 40 * 4);
    for (var i = 0; i < 16 * 15 * 4; i++) {
      d.setUint8(i, 255);
    }
    expect(Wallpapers.brightnessOf(d, 16, 40), Brightness.dark);
    expect(Wallpapers.brightnessOf(d, 16, 10), Brightness.light);
  });

  testWidgets('a click chooses and is remembered', (t) async {
    File('${dir.path}/a.jpg').createSync();
    final saved = <String>[];
    final w = make(saved: saved);
    await t.pumpWidget(Directionality(textDirection: TextDirection.ltr, child: WallpaperScope(wallpapers: w, child: const WallpaperPage())));
    await t.tap(find.text('A'));
    await t.pump();
    expect((saved.single, w.current.name), ('a.jpg', 'A'));
    await t.pumpWidget(const SizedBox());
    w.dispose();
  });
}
