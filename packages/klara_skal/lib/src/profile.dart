import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:klara_vt/klara_vt.dart';

/// A look for the terminal.
@immutable
class SkalProfile {
  const SkalProfile(this.name, this.theme, {this.dark = true});

  final String name;
  final TerminalTheme theme;

  /// Dark background: light text in the title bar and tabs.
  final bool dark;

  static const all = [_dark, _light, _midnight, _ocean, _phosphor, _paper];

  static SkalProfile named(String? name) => all.firstWhere((p) => p.name == name, orElse: () => _dark);
}

const _dark = SkalProfile(
  'Dark',
  TerminalTheme(
    background: Color(0xFF1E1E20),
    foreground: Color(0xFFF2F2F4),
    cursor: Color(0xFFA0A0A6),
    selection: Color(0x66508CDC),
    black: Color(0xFF3A3A3C),
    red: Color(0xFFFF453A),
    green: Color(0xFF32D74B),
    yellow: Color(0xFFFFD60A),
    blue: Color(0xFF3D9BFF),
    magenta: Color(0xFFDA7BFF),
    cyan: Color(0xFF5AC8F5),
    white: Color(0xFFD1D1D6),
    brightBlack: Color(0xFF7C7C82),
    brightRed: Color(0xFFFF7A71),
    brightGreen: Color(0xFF6BE37C),
    brightYellow: Color(0xFFFFE35C),
    brightBlue: Color(0xFF76B8FF),
    brightMagenta: Color(0xFFE7A4FF),
    brightCyan: Color(0xFF92DDFA),
    brightWhite: Color(0xFFFFFFFF),
    searchHitBackground: Color(0x66FFD60A),
    searchHitBackgroundCurrent: Color(0xA6FF9F0A),
    searchHitForeground: Color(0xFF000000),
  ),
);

const _light = SkalProfile(
  'Light',
  TerminalTheme(
    background: Color(0xFFFFFFFF),
    foreground: Color(0xFF1D1D1F),
    cursor: Color(0xFF7F7F85),
    selection: Color(0x4D3D8BFF),
    black: Color(0xFF1D1D1F),
    red: Color(0xFFC41A16),
    green: Color(0xFF1F7A33),
    yellow: Color(0xFF8A6100),
    blue: Color(0xFF0B5FD0),
    magenta: Color(0xFF9A2FAE),
    cyan: Color(0xFF0B7285),
    white: Color(0xFF8E8E93),
    brightBlack: Color(0xFF636366),
    brightRed: Color(0xFFE0362C),
    brightGreen: Color(0xFF2A9A45),
    brightYellow: Color(0xFFA87400),
    brightBlue: Color(0xFF2F7BEA),
    brightMagenta: Color(0xFFB54BC9),
    brightCyan: Color(0xFF138BA0),
    brightWhite: Color(0xFF48484A),
    searchHitBackground: Color(0x66FFD60A),
    searchHitBackgroundCurrent: Color(0xA6FF9F0A),
    searchHitForeground: Color(0xFF000000),
  ),
  dark: false,
);

const _midnight = SkalProfile(
  'Midnight',
  TerminalTheme(
    background: Color(0xFF000000),
    foreground: Color(0xFFF5F5F7),
    cursor: Color(0xFF5E9BFF),
    selection: Color(0x66508CDC),
    black: Color(0xFF3A3A3C),
    red: Color(0xFFFF453A),
    green: Color(0xFF32D74B),
    yellow: Color(0xFFFFD60A),
    blue: Color(0xFF3D9BFF),
    magenta: Color(0xFFDA7BFF),
    cyan: Color(0xFF5AC8F5),
    white: Color(0xFFD1D1D6),
    brightBlack: Color(0xFF7C7C82),
    brightRed: Color(0xFFFF7A71),
    brightGreen: Color(0xFF6BE37C),
    brightYellow: Color(0xFFFFE35C),
    brightBlue: Color(0xFF76B8FF),
    brightMagenta: Color(0xFFE7A4FF),
    brightCyan: Color(0xFF92DDFA),
    brightWhite: Color(0xFFFFFFFF),
    searchHitBackground: Color(0x66FFD60A),
    searchHitBackgroundCurrent: Color(0xA6FF9F0A),
    searchHitForeground: Color(0xFF000000),
  ),
);

const _ocean = SkalProfile(
  'Ocean',
  TerminalTheme(
    background: Color(0xFF0E2A47),
    foreground: Color(0xFFE6F1FB),
    cursor: Color(0xFF7FD4FF),
    selection: Color(0x665AA9E6),
    black: Color(0xFF27425E),
    red: Color(0xFFFF6B6B),
    green: Color(0xFF7EE2A8),
    yellow: Color(0xFFFFD479),
    blue: Color(0xFF6CB6FF),
    magenta: Color(0xFFC9A2FF),
    cyan: Color(0xFF64DFDF),
    white: Color(0xFFD6E6F5),
    brightBlack: Color(0xFF6C8BA8),
    brightRed: Color(0xFFFF9494),
    brightGreen: Color(0xFFA5F0C5),
    brightYellow: Color(0xFFFFE2A3),
    brightBlue: Color(0xFF9DCEFF),
    brightMagenta: Color(0xFFDEC4FF),
    brightCyan: Color(0xFF9CF0F0),
    brightWhite: Color(0xFFFFFFFF),
    searchHitBackground: Color(0x66FFD60A),
    searchHitBackgroundCurrent: Color(0xA6FF9F0A),
    searchHitForeground: Color(0xFF000000),
  ),
);

const _phosphor = SkalProfile(
  'Phosphor',
  TerminalTheme(
    background: Color(0xFF07130B),
    foreground: Color(0xFF4DFF7C),
    cursor: Color(0xFF4DFF7C),
    selection: Color(0x5533FF66),
    black: Color(0xFF10301A),
    red: Color(0xFFFF6B5E),
    green: Color(0xFF33FF66),
    yellow: Color(0xFFD8FF5A),
    blue: Color(0xFF4FD3A0),
    magenta: Color(0xFF9BE870),
    cyan: Color(0xFF5CFFC0),
    white: Color(0xFFB8FFC8),
    brightBlack: Color(0xFF3F8F57),
    brightRed: Color(0xFFFF9A8F),
    brightGreen: Color(0xFF7DFF9C),
    brightYellow: Color(0xFFE8FF96),
    brightBlue: Color(0xFF86F0C6),
    brightMagenta: Color(0xFFC0FA9E),
    brightCyan: Color(0xFF9CFFDA),
    brightWhite: Color(0xFFE8FFEE),
    searchHitBackground: Color(0x66FFD60A),
    searchHitBackgroundCurrent: Color(0xA6FF9F0A),
    searchHitForeground: Color(0xFF000000),
  ),
);

const _paper = SkalProfile(
  'Paper',
  TerminalTheme(
    background: Color(0xFFF6EFDF),
    foreground: Color(0xFF3B3228),
    cursor: Color(0xFFA5713A),
    selection: Color(0x4DD08A3C),
    black: Color(0xFF3B3228),
    red: Color(0xFFB23A2E),
    green: Color(0xFF5B7B1E),
    yellow: Color(0xFF9A6B00),
    blue: Color(0xFF2D6A94),
    magenta: Color(0xFF8C4A79),
    cyan: Color(0xFF2E7D73),
    white: Color(0xFF9C8F7A),
    brightBlack: Color(0xFF7A6E5C),
    brightRed: Color(0xFFCF5446),
    brightGreen: Color(0xFF73982D),
    brightYellow: Color(0xFFB98410),
    brightBlue: Color(0xFF4286B3),
    brightMagenta: Color(0xFFA8629A),
    brightCyan: Color(0xFF43988D),
    brightWhite: Color(0xFF54493A),
    searchHitBackground: Color(0x66FFD60A),
    searchHitBackgroundCurrent: Color(0xA6FF9F0A),
    searchHitForeground: Color(0xFF000000),
  ),
  dark: false,
);

/// What the user chose in Skal's settings, kept in `~/.config/klara/skal.json`.
class SkalSettings extends ChangeNotifier {
  SkalSettings([this.file]) {
    final f = file;
    if (f == null) return;
    try {
      final j = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
      if (j['profile'] case final String s) _profile = SkalProfile.named(s);
      if (j['fontSize'] case final num n) _fontSize = n.toDouble().clamp(minFont, maxFont);
      if (j['cursor'] case final String s) _cursor = TerminalCursorType.values.asNameMap()[s] ?? _cursor;
      if (j['scrollback'] case final num n) _scrollback = n.toInt().clamp(0, 100000);
    } on Object catch (e) {
      // None yet, or edited by hand into something else: the defaults.
      if (e is! FileSystemException) debugPrint('[Skal] ${f.path}: $e');
    }
  }

  factory SkalSettings.ofUser() {
    final env = Platform.environment;
    final base = (env['XDG_CONFIG_HOME'] ?? '').startsWith('/') ? env['XDG_CONFIG_HOME']! : '${env['HOME']}/.config';
    return SkalSettings(File('$base/klara/skal.json'));
  }

  static const minFont = 8.0, maxFont = 40.0;

  final File? file;
  SkalProfile _profile = _dark;
  double _fontSize = 13;
  TerminalCursorType _cursor = TerminalCursorType.block;
  int _scrollback = 10000;

  SkalProfile get profile => _profile;
  set profile(SkalProfile v) => _set(() => _profile = v);

  double get fontSize => _fontSize;
  set fontSize(double v) => _set(() => _fontSize = v.clamp(minFont, maxFont));

  /// Used until a program asks for another shape.
  TerminalCursorType get cursor => _cursor;
  set cursor(TerminalCursorType v) => _set(() => _cursor = v);

  /// Lines kept above the screen, for terminals opened from now on.
  int get scrollback => _scrollback;
  set scrollback(int v) => _set(() => _scrollback = v);

  void _set(VoidCallback change) {
    change();
    notifyListeners();
    final f = file;
    if (f == null) return;
    try {
      f.parent.createSync(recursive: true);
      final tmp = File('${f.path}.new')
        ..writeAsStringSync(const JsonEncoder.withIndent('  ').convert({
          'profile': _profile.name,
          'fontSize': _fontSize,
          'cursor': _cursor.name,
          'scrollback': _scrollback,
        }));
      tmp.renameSync(f.path);
    } on FileSystemException catch (e) {
      debugPrint('[Skal] settings not saved: $e');
    }
  }
}
