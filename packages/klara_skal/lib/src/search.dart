import 'package:flutter/widgets.dart';
import 'package:klara_vt/klara_vt.dart';

import 'session.dart';

/// A line as the program wrote it: rows wrapped by the screen joined again,
/// with the place of every UTF-16 unit.
class LogicalLine {
  LogicalLine(this.text, this.cells, this.ends);
  final String text;

  /// Where each unit of [text] starts, and the cell after it.
  final List<CellOffset> cells, ends;

  static LogicalLine at(Buffer buffer, int row) {
    final lines = buffer.lines;
    var first = row;
    while (first > 0 && lines[first].isWrapped) {
      first--;
    }
    final text = StringBuffer();
    final cells = <CellOffset>[], ends = <CellOffset>[];
    for (var y = first; y < lines.length && (y == first || lines[y].isWrapped); y++) {
      final line = lines[y];
      final n = line.getTrimmedLength(line.length);
      for (var x = 0; x < n; x++) {
        final code = line.getCodePoint(x);
        if (code == 0 && x > 0 && line.getWidth(x - 1) == 2) continue;
        final c = code == 0 ? ' ' : String.fromCharCode(code);
        text.write(c);
        for (var i = 0; i < c.length; i++) {
          cells.add(CellOffset(x, y));
          ends.add(CellOffset(x + (line.getWidth(x) == 2 ? 2 : 1), y));
        }
      }
    }
    return LogicalLine('$text', cells, ends);
  }
}

final _url = RegExp(r'''(?:https?|ftp|file)://[^\s<>"'`{}|\\^]+''');

/// The link under a cell, without punctuation that belongs to the sentence.
String? linkAt(Buffer buffer, CellOffset at) {
  final line = LogicalLine.at(buffer, at.y);
  for (final m in _url.allMatches(line.text)) {
    var url = m[0]!;
    while (url.isNotEmpty && '.,;:!?'.contains(url[url.length - 1]) ||
        (url.endsWith(')') && !url.contains('(')) ||
        (url.endsWith(']') && !url.contains('['))) {
      url = url.substring(0, url.length - 1);
    }
    for (var i = m.start; i < m.start + url.length; i++) {
      final a = line.cells[i], b = line.ends[i];
      if (a.y == at.y && at.x >= a.x && at.x < b.x) return url;
    }
  }
  return null;
}

/// ⌘F in one terminal. Matches count from the newest.
class SkalSearch extends ChangeNotifier {
  SkalSearch(this.session, this._theme);

  static const limit = 1000;

  final SkalSession session;
  final TerminalTheme Function() _theme;
  final TextEditingController field = TextEditingController();
  final FocusNode focus = FocusNode(debugLabel: 'Skal search');
  final List<(CellAnchor, CellAnchor)> _found = [];
  final List<TerminalHighlight> _marks = [];
  String _query = '';
  int _at = 0;

  int get count => _found.length;

  /// 1 is the newest match; 0 when there are none.
  int get position => _found.isEmpty ? 0 : _at + 1;
  bool get nothing => _query.isNotEmpty && _found.isEmpty;

  void find(String query) {
    _query = query;
    _at = 0;
    _scan();
    _show();
  }

  /// [by] 1 goes to the next older match, -1 to the next newer one.
  void step(int by) {
    final old = _found.isEmpty ? null : _found[_at].$1;
    final where = old != null && old.attached ? old.offset : null;
    _scan(); // there may be new output
    if (_found.isNotEmpty) {
      final same = where == null ? -1 : _found.indexWhere((f) => f.$1.offset == where);
      _at = same < 0 ? 0 : (same + by) % _found.length;
    }
    _show();
  }

  void _scan() {
    clear();
    if (_query.isEmpty) return;
    final buffer = session.terminal.buffer;
    final needle = _query.toLowerCase();
    for (var y = buffer.lines.length - 1; y >= 0 && _found.length < limit; y--) {
      if (buffer.lines[y].isWrapped && y > 0) continue;
      final line = LogicalLine.at(buffer, y);
      final text = line.text.toLowerCase();
      if (text.length != line.text.length) continue; // a letter that grew
      final here = <(CellAnchor, CellAnchor)>[];
      for (var i = text.indexOf(needle); i >= 0; i = text.indexOf(needle, i + needle.length)) {
        here.add((buffer.createAnchorFromOffset(line.cells[i]), buffer.createAnchorFromOffset(line.ends[i + needle.length - 1])));
      }
      _found.addAll(here.reversed);
    }
  }

  void _show() {
    for (final m in _marks.toList()) {
      m.dispose();
    }
    _marks.clear();
    final t = _theme();
    for (final (i, f) in _found.indexed) {
      _marks.add(session.controller.highlight(p1: f.$1, p2: f.$2, color: i == _at ? t.searchHitBackgroundCurrent : t.searchHitBackground));
    }
    final view = session.view.currentState;
    if (_found.isNotEmpty && view != null && session.scroll.hasClients) {
      final p = session.scroll.position;
      final top = _found[_at].$1.offset.y * view.renderTerminal.lineHeight;
      if (top < p.pixels || top > p.pixels + p.viewportDimension - view.renderTerminal.lineHeight * 3) {
        session.scroll.jumpTo((top - p.viewportDimension / 2).clamp(0, p.maxScrollExtent));
      }
    }
    notifyListeners();
  }

  void clear() {
    for (final m in _marks.toList()) {
      m.dispose();
    }
    _marks.clear();
    for (final (a, b) in _found) {
      a.dispose();
      b.dispose();
    }
    _found.clear();
  }

  @override
  void dispose() {
    field.dispose();
    focus.dispose();
    super.dispose();
  }
}
