import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:klara_session/klara_session.dart';
import 'package:sora/src/keyboard_text.dart';
import 'package:sora/src/session/login_view.dart';

void main() {
  testWidgets('keys type, replace the selection, delete and submit', (t) async {
    KeyboardTextInput.install();
    addTearDown(KeyboardTextInput.uninstall);
    final c = TextEditingController(text: 'ab');
    String? submitted;
    await t.pumpWidget(WidgetsApp(
      color: const Color(0xFF000000),
      onGenerateRoute: (_) => PageRouteBuilder<void>(
        pageBuilder: (_, _, _) => EditableText(
          controller: c,
          focusNode: FocusNode(),
          autofocus: true,
          selectAllOnFocus: false,
          style: const TextStyle(fontSize: 12),
          cursorColor: const Color(0xFF000000),
          backgroundCursorColor: const Color(0xFF000000),
          onSubmitted: (s) => submitted = s,
        ),
      ),
    ));
    await t.pump();
    c.selection = const TextSelection.collapsed(offset: 2);
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.keyC);
    expect(c.text, 'abc');
    // What the XKB layout says counts, not the key cap.
    await t.sendKeyEvent(LogicalKeyboardKey.keyD, character: 'я');
    expect(c.text, 'abcя');
    await t.sendKeyEvent(LogicalKeyboardKey.backspace);
    expect(c.text, 'abc');
    c.selection = const TextSelection(baseOffset: 0, extentOffset: 2);
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.keyX);
    expect((c.text, c.selection.baseOffset), ('xc', 1));
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyQ);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    expect(c.text, 'xc');
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(submitted, 'xc');
  });

  testWidgets('typing again after a wrong password', (t) async {
  KeyboardTextInput.install();
  addTearDown(KeyboardTextInput.uninstall);
  final tries = <String>[];
  await t.pumpWidget(WidgetsApp(
    color: const Color(0xFF000000),
    onGenerateRoute: (_) => PageRouteBuilder<void>(
      pageBuilder: (_, _, _) => LoginView(
        accounts: const [Account(userName: 'ana', realName: 'Ana')],
        onLogin: (_, p) async {
          tries.add(p);
          await Future<void>.delayed(const Duration(milliseconds: 100));
          return 'no';
        },
      ),
    ),
  ));
  await t.pump();
  for (var round = 0; round < 3; round++) {
    for (final k in [LogicalKeyboardKey.keyR, LogicalKeyboardKey.keyI, LogicalKeyboardKey.keyG]) {
      await t.sendKeyEvent(k);
    }
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pump(const Duration(milliseconds: 200));
    await t.pump(const Duration(seconds: 1));
  }
  expect(tries, ['rig', 'rig', 'rig']);
  await t.pumpWidget(const SizedBox());
});
}
