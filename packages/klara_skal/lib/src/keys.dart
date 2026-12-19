import 'package:flutter/services.dart';

final Map<PhysicalKeyboardKey, String> _letters = {
  for (var i = 0; i < 26; i++) PhysicalKeyboardKey(PhysicalKeyboardKey.keyA.usbHidUsage + i): String.fromCharCode(0x61 + i),
};

final Map<PhysicalKeyboardKey, String> _others = {
  PhysicalKeyboardKey.digit0: '0', PhysicalKeyboardKey.digit1: '1', PhysicalKeyboardKey.digit2: '2',
  PhysicalKeyboardKey.digit3: '3', PhysicalKeyboardKey.digit4: '4', PhysicalKeyboardKey.digit5: '5',
  PhysicalKeyboardKey.digit6: '6', PhysicalKeyboardKey.digit7: '7', PhysicalKeyboardKey.digit8: '8',
  PhysicalKeyboardKey.digit9: '9', PhysicalKeyboardKey.minus: '-', PhysicalKeyboardKey.equal: '=',
  PhysicalKeyboardKey.bracketLeft: '[', PhysicalKeyboardKey.bracketRight: ']', PhysicalKeyboardKey.backslash: r'\',
  PhysicalKeyboardKey.semicolon: ';', PhysicalKeyboardKey.quote: "'", PhysicalKeyboardKey.backquote: '`',
  PhysicalKeyboardKey.comma: ',', PhysicalKeyboardKey.period: '.', PhysicalKeyboardKey.slash: '/',
  PhysicalKeyboardKey.space: ' ',
};

/// The ASCII character a key stands for in shortcuts: that of the layout, or
/// where the layout has another script (Cyrillic, Greek) the one that a US
/// keyboard has there, so ⌃C is the same key in every layout.
String? shortcutKey(KeyEvent e) {
  final id = e.logicalKey.keyId;
  final letter = _letters[e.physicalKey];
  if (id >= 0x61 && id <= 0x7a) return String.fromCharCode(id);
  if (letter != null) return id > 0x20 && id < 0x7f ? String.fromCharCode(id) : letter;
  if (id >= 0x20 && id < 0x7f) return String.fromCharCode(id);
  return _others[e.physicalKey];
}

bool isModifier(KeyEvent e) => _modifiers.contains(e.physicalKey);

final Set<PhysicalKeyboardKey> _modifiers = {
      PhysicalKeyboardKey.shiftLeft, PhysicalKeyboardKey.shiftRight, PhysicalKeyboardKey.controlLeft,
      PhysicalKeyboardKey.controlRight, PhysicalKeyboardKey.altLeft, PhysicalKeyboardKey.altRight,
      PhysicalKeyboardKey.metaLeft, PhysicalKeyboardKey.metaRight, PhysicalKeyboardKey.capsLock,
      PhysicalKeyboardKey.numLock, PhysicalKeyboardKey.fn,
    };

/// The menu action of a shortcut: ⌘ as on the Mac, or ⌃⇧ as in other Linux
/// terminals, whose keys programs never get anyway.
String? skalShortcut(KeyEvent e) {
  final kb = HardwareKeyboard.instance;
  final meta = kb.isMetaPressed, ctrl = kb.isControlPressed, shift = kb.isShiftPressed;
  if (kb.isAltPressed || (!meta && !ctrl)) return null;
  final k = shortcutKey(e);
  if (meta && ctrl) return k == 'f' ? 'enter_fullscreen' : null;
  if (meta) {
    return switch ((k, shift)) {
      ('n', false) => 'new_window',
      ('t', false) => 'new_tab',
      ('d', false) => 'split_right',
      ('d', true) => 'split_down',
      ('w', false) => 'close_pane',
      ('w', true) => 'close_window',
      ('c', false) => 'copy',
      ('v', false) => 'paste',
      ('a', false) => 'select_all',
      ('f', false) => 'find',
      ('g', false) => 'find_next',
      ('g', true) => 'find_previous',
      ('k', false) => 'clear',
      ('0', false) => 'font_default',
      ('=' || '+', _) => 'font_bigger',
      ('-' || '_', _) => 'font_smaller',
      (']' || '}', true) => 'next_tab',
      ('[' || '{', true) => 'previous_tab',
      (']', false) => 'next_pane',
      ('[', false) => 'previous_pane',
      (',', false) => 'settings',
      ('m', false) => 'minimize',
      ('h', false) => 'hide',
      ('q', false) => 'quit',
      (final String d, false) when d.compareTo('1') >= 0 && d.compareTo('9') <= 0 && d.length == 1 => 'tab_$d',
      _ => null,
    };
  }
  if (e.logicalKey == LogicalKeyboardKey.tab) return shift ? 'previous_tab' : 'next_tab';
  if (!shift) return k == '=' || k == '+' ? 'font_bigger' : (k == '0' ? 'font_default' : null);
  return switch (k) {
    'c' => 'copy',
    'v' => 'paste',
    't' => 'new_tab',
    'n' => 'new_window',
    'w' => 'close_pane',
    'f' => 'find',
    '=' || '+' => 'font_bigger',
    _ => null,
  };
}

/// What ⌃ and ⌥ with a character key send. Null: an ordinary key.
String? controlText(KeyEvent e) {
  final kb = HardwareKeyboard.instance;
  final ctrl = kb.isControlPressed, alt = kb.isAltPressed;
  if (!ctrl && !alt) return null;
  if (e.logicalKey == LogicalKeyboardKey.backspace) return '${alt ? '\x1b' : ''}${ctrl ? '\x08' : '\x7f'}';
  if (e.logicalKey == LogicalKeyboardKey.enter) return alt ? '\x1b\r' : null;
  final k = shortcutKey(e);
  if (k == null) return null;
  if (!ctrl) {
    final c = e.character;
    final typed = c != null && c.length == 1 && c.codeUnitAt(0) >= 0x20 && c.codeUnitAt(0) < 0x7f ? c : null;
    return '\x1b${typed ?? (kb.isShiftPressed ? k.toUpperCase() : k)}';
  }
  final code = switch (k) {
    ' ' || '@' || '2' => 0,
    '[' || '{' || '3' => 0x1b,
    r'\' || '|' || '4' => 0x1c,
    ']' || '}' || '5' => 0x1d,
    '^' || '6' => 0x1e,
    '-' || '_' || '/' || '?' || '7' => 0x1f,
    '8' => 0x7f,
    _ => k.length == 1 && k.codeUnitAt(0) >= 0x61 && k.codeUnitAt(0) <= 0x7a ? k.codeUnitAt(0) & 0x1f : null,
  };
  return code == null ? null : '${alt ? '\x1b' : ''}${String.fromCharCode(code)}';
}
