import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:klara_vt/klara_vt.dart';

/// What differs from xterm.dart 4.0.0.
void main() {
  late Terminal t;
  late String sent;
  setUp(() {
    sent = '';
    t = Terminal(onOutput: (s) => sent += s)..resize(20, 5);
  });
  String row(int y) => t.buffer.lines[y + t.buffer.scrollBack].getText().trimRight();
  int attrs(int x) => t.buffer.lines[0].getAttributes(x);

  test('vim: modifyOtherKeys, kitty keys and queries leave text and style alone', () {
    t.write('\x1b[>4;2m\x1b[?u\x1b[>1u\x1b[?2026\$p\x1bP+q544e\x1b\\\x1bP\$qm\x1b\\\x1b_Gi=1\x1b\\\x1b[2 qok');
    expect(row(0), 'ok');
    expect(attrs(0), 0);
    expect(t.cursorShape, 2);
  });

  test('colours and underline in colon form', () {
    t.write('\x1b[4:3mA\x1b[4:0mB\x1b[38:2::1:2:3mC\x1b[38:2:1:2:3mD\x1b[38;2;1;2;3mE\x1b[38:5:9mF\x1b[0;58;2;9;9;9;1mG\x1b[22mH\x1b[38mI\x1b[38;2;1mJ');
    final l = t.buffer.lines[0];
    expect([attrs(0), attrs(1)], [CellFlags.underline, 0]);
    expect({l.getForeground(2), l.getForeground(3), l.getForeground(4)}, {0x010203 | CellColor.rgb});
    expect(l.getForeground(5), 9 | CellColor.palette);
    expect([attrs(6), attrs(7)], [CellFlags.bold, 0]);
    expect(row(0), 'ABCDEFGHIJ');
  });

  test('missing parameters mean the default', () {
    t.write('\x1b[;5Hx\x1b[3Hy\x1b[0;0rz');
    expect(row(0), 'z   x');
    expect(row(2), 'y');
  });

  test('sequences split anywhere', () {
    const s = 'a\x1b[1;31mb\x1bP+q\x1b\\c\x1b]0;one;two\x07d';
    String? title;
    t.onTitleChange = (v) => title = v;
    for (final c in s.split('')) {
      t.write(c);
    }
    expect(row(0), 'abcd');
    expect(title, 'one;two');
  });

  test('the cursor stays with its text when the width changes', () {
    t.write('a sentence of 26 letters..\r\n\$ cd');
    t.resize(10, 5);
    t.write('X');
    expect([for (var y = 0; y < 5; y++) row(y)], ['a sentence', ' of 26 let', 'ters..', r'$ cdX', '']);
    t.resize(40, 5);
    t.write('Y');
    expect([row(0), row(1)], ['a sentence of 26 letters..', r'$ cdXY']);
    t.resize(30, 3);
    t.write('\x1b[2;5H\x1b[K');
    t.resize(40, 3);
    expect(row(1), r'$ cd', reason: 'erased cells stay erased');
  });

  test('reset', () {
    t.write('\x1b[?1049h\x1b[?1000h\x1b[?2004h\x1b[31mabc\x1bcx');
    expect((t.isUsingAltBuffer, t.mouseMode, t.bracketedPasteMode, row(0)), (false, MouseMode.none, false, 'x'));
    expect(t.buffer.lines[0].getForeground(0), 0);
  });

  test('reports', () {
    t.write('\x1b[2;3H\x1b[6n');
    expect(sent, '\x1b[2;3R');
    sent = '';
    t.write('\x1b[?1h');
    t.keyInput(TerminalKey.arrowUp);
    t.keyInput(TerminalKey.keyB, alt: true);
    expect(sent, '\x1bOA\x1bb');
  });

  test('wide and combining characters', () {
    t.write('${'x' * 19}漢');
    expect(row(0), 'x' * 19);
    expect(row(1), '漢');
    t.write('\r\ne\u0301!');
    expect(row(2), 'e!');
  });

  testWidgets('mouse: clicks, drags and the wheel reach programs; Shift selects', (w) async {
    final controller = TerminalController();
    await w.pumpWidget(WidgetsApp(
      color: const Color(0xFF000000),
      builder: (_, _) => TerminalView(t, controller: controller, hardwareKeyboardOnly: true, padding: const EdgeInsets.all(10)),
    ));
    await w.pump();
    final cell = w.state<TerminalViewState>(find.byType(TerminalView)).renderTerminal.cellSize;
    expect((cell.width % 1, cell.height % 1), (0, 0));
    Offset at(int x, int y) => Offset(10 + cell.width * (x + 0.5), 10 + cell.height * (y + 0.5));
    t.write('hello');
    sent = '';
    t.write('\x1b[?1002h\x1b[?1006h');
    final g = await w.startGesture(at(1, 1), kind: PointerDeviceKind.mouse);
    await g.moveTo(at(3, 1));
    await g.moveTo(at(3, 2));
    await g.up();
    await w.pump(const Duration(seconds: 1));
    expect(sent, '\x1b[<0;2;2M\x1b[<32;4;2M\x1b[<32;4;3M\x1b[<0;4;3m');
    expect(controller.selection, isNull);
    t.mouseInput(TerminalMouseButton.wheelUp, TerminalMouseButtonState.down, const CellOffset(0, 0));
    expect(sent, endsWith('\x1b[<64;1;1M'));
    sent = '';
    t.write('\x1b[?1002l');
    final s = await w.startGesture(at(0, 0), kind: PointerDeviceKind.mouse);
    await s.moveTo(at(2, 0));
    await s.moveTo(at(4, 0));
    await s.up();
    await w.pump(const Duration(seconds: 1));
    expect(sent, '');
    expect(t.buffer.getText(controller.selection), 'hello');
  });
}
