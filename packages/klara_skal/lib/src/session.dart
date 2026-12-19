import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:klara_vt/klara_vt.dart';

import 'link.dart';

typedef StartLink = Future<SkalLink> Function(String? directory);

/// One program in one pane: its screen, its process and what the window
/// shows about it. Lives on while its tab is hidden.
class SkalSession extends ChangeNotifier {
  SkalSession({String? directory, StartLink? start, SkalLink? link, int scrollback = 10000})
      : _directory = directory,
        command = link != null {
    terminal = Terminal(
      maxLines: scrollback,
      platform: TerminalTargetPlatform.linux,
      onOutput: _write,
      onResize: (w, h, _, _) => _resized(w, h),
      onTitleChange: (t) {
        _title = t.replaceAll(RegExp(r'[\x00-\x1f\x7f]'), '').trim();
        _changed();
      },
      onBell: () => onBell?.call(),
    );
    _utf8 = const Utf8Decoder(allowMalformed: true).startChunkedConversion(_Sink(terminal.write));
    if (link != null) {
      _attach(link);
    } else {
      unawaited(_start(start ?? _startHelper));
    }
  }

  static Future<SkalLink> _startHelper(String? directory) async {
    final helper = findSkal();
    if (helper == null) throw const FileSystemException('The program “skal” was not found');
    return SkalLink.process(await Process.start(helper, const ['--stdio'], workingDirectory: directory));
  }

  late final Terminal terminal;
  final TerminalController controller = TerminalController();
  final ScrollController scroll = ScrollController();
  final FocusNode focus = FocusNode(debugLabel: 'Skal');
  final GlobalKey<TerminalViewState> view = GlobalKey();

  /// Runs one program somebody asked for (`skal htop`), not a shell.
  final bool command;

  VoidCallback? onBell;

  /// The program ended and the pane has nothing left to show.
  VoidCallback? onFinished;

  SkalLink? _link;
  late final ByteConversionSink _utf8;
  final String? _directory;
  final DateTime _born = DateTime.now();
  int _pid = 0;
  (int, int)? _size;
  String _title = '';
  String _process = '';
  String _commandLine = '';
  bool _over = false;
  bool _disposed = false;
  Timer? _look;

  int get pid => _pid;

  /// The program ended; what it printed stays until a key is pressed.
  bool get over => _over;

  // ── start and end ────────────────────────────────────────────────────────

  Future<void> _start(StartLink start) async {
    try {
      var dir = _directory;
      if (dir != null && !Directory(dir).existsSync()) dir = null;
      final link = await start(dir ?? Platform.environment['HOME']);
      if (_disposed) return link.close();
      _attach(link);
    } on Exception catch (e) {
      _note(e is FileSystemException ? e.message : '$e');
    }
  }

  void _attach(SkalLink link) {
    _link = link;
    link
      ..onCommand = (c) {
        _commandLine = c;
        _lookSoon();
      }
      ..onPid = (p) {
        _pid = p;
        _lookSoon();
      }
      ..onOutput = _queueOutput
      ..onExit = (s) {
        _exit = (s,);
        _pump();
      };
    final size = _size;
    if (size != null) link.resize(size.$1, size.$2);
  }

  void _note(String text) {
    _over = true;
    terminal.write('\x1b[!p\x1b[?1049l\r\n\x1b[2m[$text]\x1b[0m\r\n\x1b[?25l');
    _changed();
  }

  void _ended(int? status) {
    _look?.cancel();
    // A shell somebody left closes its pane, whatever its last command
    // returned. One that fails right away has something to say.
    final failed = status != 0 && DateTime.now().difference(_born) < const Duration(seconds: 2);
    if (!command && !failed) {
      _over = true;
      onFinished?.call();
      return;
    }
    _note(status == 0 || status == null ? 'Process completed' : 'Process exited with code $status');
  }

  // ── output ───────────────────────────────────────────────────────────────

  static const _high = 1 << 20, _low = 1 << 18, _piece = 8192;
  final Queue<Uint8List> _queue = Queue();
  int _queued = 0;
  bool _paused = false;
  Timer? _pumping;
  (int?,)? _exit;

  void _queueOutput(Uint8List data) {
    _queue.add(data);
    _queued += data.length;
    if (_queued > _high && !_paused) {
      _paused = true;
      _link?.pause();
    }
    _pumping ??= Timer(Duration.zero, _pump);
  }

  /// Feeds the screen in short slices, so a flood of output cannot freeze
  /// the desktop.
  void _pump() {
    _pumping = null;
    if (_disposed) return;
    final t = Stopwatch()..start();
    while (_queue.isNotEmpty && t.elapsedMilliseconds < 6) {
      final b = _queue.removeFirst();
      final n = b.length > _piece ? _piece : b.length;
      if (n < b.length) _queue.addFirst(Uint8List.sublistView(b, n));
      _queued -= n;
      _utf8.add(n < b.length ? Uint8List.sublistView(b, 0, n) : b);
    }
    if (_paused && _queued < _low) {
      _paused = false;
      _link?.resume();
    }
    _lookSoon();
    if (_queue.isNotEmpty) {
      _pumping = Timer(const Duration(milliseconds: 1), _pump);
    } else if (_exit case (final status,)) {
      _exit = null;
      _ended(status);
    }
  }

  // ── input ────────────────────────────────────────────────────────────────

  void _write(String text) {
    if (!_over) _link?.write(utf8.encode(text));
  }

  /// Types [text] as if it came from the keyboard.
  void type(String text) {
    _write(text);
    toEnd();
  }

  void paste(String text) {
    // Return is what the key sends; the end mark inside the text would let
    // the rest run as typed commands.
    var t = text.replaceAll('\r\n', '\r').replaceAll('\n', '\r');
    if (terminal.bracketedPasteMode) {
      t = '\x1b[200~${t.replaceAll(RegExp('\x1b\\[20[01]~'), '')}\x1b[201~';
    }
    controller.clearSelection();
    type(t);
  }

  void toEnd() {
    if (scroll.hasClients) scroll.jumpTo(scroll.position.maxScrollExtent);
  }

  void _resized(int columns, int rows) {
    if (_size == (columns, rows)) return;
    _size = (columns, rows);
    _link?.resize(columns, rows);
    // Called during layout.
    WidgetsBinding.instance.addPostFrameCallback((_) => _changed());
  }

  bool _reported = false;

  /// Tells programs that asked (vim, tmux) whether they have the keyboard.
  void reportFocus(bool focused) {
    if (terminal.reportFocusMode && focused != _reported) _write(focused ? '\x1b[I' : '\x1b[O');
    _reported = focused;
  }

  /// ⌘K: only the line being edited stays.
  void clear() {
    if (terminal.isUsingAltBuffer || _over) return;
    terminal.write('\x1b[2J\x1b[3J\x1b[H');
    if (busy == null) _write('\x0c'); // the shell draws its prompt again
    controller.clearSelection();
  }

  String get selectedText {
    final s = controller.selection;
    // Not the empty rows below the text.
    return s == null ? '' : terminal.buffer.getText(s).replaceFirst(RegExp(r'\n+$'), '');
  }

  void selectAll() {
    final b = terminal.buffer;
    controller.setSelection(b.createAnchor(0, 0), b.createAnchor(terminal.viewWidth, b.lines.length - 1), mode: SelectionMode.line);
  }

  // ── what runs in it ──────────────────────────────────────────────────────

  static (int group, int foreground)? _groups(int pid) {
    try {
      final s = File('/proc/$pid/stat').readAsStringSync();
      // The name may contain spaces and brackets; fields start after it.
      final f = s.substring(s.lastIndexOf(')') + 2).split(' ');
      return (int.parse(f[2]), int.parse(f[5]));
    } on Exception {
      return null;
    }
  }

  static String? _name(int pid) {
    try {
      return File('/proc/$pid/comm').readAsStringSync().trim();
    } on Exception {
      return null;
    }
  }

  /// The program that has the terminal: the shell, or what it runs now.
  int get _foreground {
    if (_pid == 0) return 0;
    final g = _groups(_pid);
    return g == null || g.$2 <= 0 ? _pid : g.$2;
  }

  /// The name of a program that closing would interrupt, or null.
  String? get busy {
    if (_over || _pid == 0) return null;
    final fg = _foreground;
    if (!command && fg == _pid) return null;
    return _name(fg) ?? _name(_pid);
  }

  /// The folder the shell is in, for a new tab.
  String? get directory {
    for (final p in {_foreground, _pid}) {
      if (p == 0) continue;
      try {
        return Link('/proc/$p/cwd').targetSync();
      } on FileSystemException {
        continue;
      }
    }
    return _directory;
  }

  void _lookSoon() {
    if (_disposed || _over) return;
    _look ??= Timer(const Duration(milliseconds: 250), () {
      _look = null;
      final name = _name(_foreground) ?? _process;
      if (name == _process) return;
      _process = name;
      _changed();
    });
  }

  /// Name on the tab: what the program calls itself, else what it is.
  String get title {
    if (_title.isNotEmpty) return _title;
    if (command && _commandLine.isNotEmpty) return _commandLine;
    return _process.isEmpty ? 'Skal' : _process;
  }

  /// Title of the window, as in “ana — vim — 80×24”.
  String get windowTitle => [
        if (_title.isEmpty) Platform.environment['USER'] ?? '' else _title,
        _process,
        '${terminal.viewWidth}×${terminal.viewHeight}',
      ].where((s) => s.isNotEmpty).join(' — ');

  /// Ends the program but keeps the picture, for a window that fades out.
  void hangUp() {
    _disposed = true;
    _look?.cancel();
    _pumping?.cancel();
    _queue.clear();
    _link?.close();
    _link = null;
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    hangUp();
    controller.dispose();
    scroll.dispose();
    focus.dispose();
    super.dispose();
  }
}

class _Sink implements Sink<String> {
  _Sink(this._add);
  final void Function(String) _add;

  @override
  void add(String data) => _add(data);

  @override
  void close() {}
}
