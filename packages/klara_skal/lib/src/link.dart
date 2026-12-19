import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// The `skal` helper that owns a program's pseudo terminal, reached over its
/// stdin/stdout or over a socket. See `skal/skal.cc` for the frames.
class SkalLink {
  SkalLink(Stream<List<int>> input, this._send, this._close) {
    _sub = input.listen(_feed, onError: (_) => _ended(), onDone: _ended);
  }

  factory SkalLink.process(Process p) {
    unawaited(p.stderr.drain<void>().catchError((_) {}));
    unawaited(p.stdin.done.catchError((_) {}));
    return SkalLink(p.stdout, p.stdin.add, () => unawaited(p.stdin.close().catchError((_) {})));
  }

  factory SkalLink.socket(Socket s) {
    unawaited(s.done.catchError((_) {}));
    return SkalLink(s, s.add, s.destroy);
  }

  final void Function(List<int>) _send;
  final void Function() _close;
  late final StreamSubscription<List<int>> _sub;

  void Function(String command)? onCommand;
  void Function(int pid)? onPid;
  void Function(Uint8List data)? onOutput;

  /// The program ended; null when the helper went away without saying.
  void Function(int? status)? onExit;

  Uint8List _rest = Uint8List(0);
  bool _done = false;

  bool get closed => _done;

  void _feed(List<int> chunk) {
    Uint8List b;
    if (_rest.isEmpty) {
      b = chunk is Uint8List ? chunk : Uint8List.fromList(chunk);
    } else {
      b = Uint8List(_rest.length + chunk.length)
        ..setAll(0, _rest)
        ..setAll(_rest.length, chunk);
    }
    var at = 0;
    while (b.length - at >= 5 && !_done) {
      final n = ByteData.sublistView(b, at + 1, at + 5).getUint32(0);
      if (b.length - at - 5 < n) break;
      final data = Uint8List.sublistView(b, at + 5, at + 5 + n);
      switch (b[at]) {
        case 0x68: // h
          onCommand?.call(utf8.decode(data, allowMalformed: true));
        case 0x70: // p
          onPid?.call(int.tryParse(String.fromCharCodes(data)) ?? 0);
        case 0x64: // d
          onOutput?.call(data);
        case 0x78: // x
          _finish(data.isEmpty ? null : data[0]);
      }
      at += 5 + n;
    }
    _rest = at == b.length ? Uint8List(0) : Uint8List.sublistView(b, at);
  }

  void _ended() => _finish(null);

  void _finish(int? status) {
    if (_done) return;
    _done = true;
    onExit?.call(status);
  }

  void _frame(int type, List<int> data) {
    if (_done) return;
    final f = Uint8List(5 + data.length)
      ..[0] = type
      ..setAll(5, data);
    ByteData.sublistView(f, 1, 5).setUint32(0, data.length);
    try {
      _send(f);
    } catch (_) {
      _ended();
    }
  }

  /// Input for the program. Large pastes go in pieces the helper accepts.
  void write(List<int> data) {
    const piece = 64 * 1024;
    for (var i = 0; i < data.length; i += piece) {
      _frame(0x64, data.sublist(i, i + piece < data.length ? i + piece : data.length));
    }
  }

  void resize(int columns, int rows) => _frame(0x72, [columns >> 8 & 255, columns & 255, rows >> 8 & 255, rows & 255]);

  /// Stop reading; the program then waits, as with any full terminal.
  void pause() => _sub.pause();
  void resume() => _sub.resume();

  /// Hang up: the program gets SIGHUP.
  void close() {
    _done = true;
    _close();
    unawaited(_sub.cancel());
  }
}

/// Where the helper is: `$KLARA_SKAL`, next to the compositor, in `PATH`, or
/// in this repository when Sora runs from it.
String? findSkal([Map<String, String>? env]) {
  final e = env ?? Platform.environment;
  final exe = File(Platform.resolvedExecutable).parent.path;
  final candidates = [
    if ((e['KLARA_SKAL'] ?? '').isNotEmpty) e['KLARA_SKAL']!,
    '$exe/skal',
    for (final d in (e['PATH'] ?? '').split(':'))
      if (d.startsWith('/')) '$d/skal',
  ];
  for (var d = File(Platform.resolvedExecutable).parent; d.path != d.parent.path; d = d.parent) {
    candidates.add('${d.path}/klara/build/skal');
  }
  for (final c in candidates) {
    final s = FileStat.statSync(c);
    if (s.type == FileSystemEntityType.file && s.mode & 0x49 != 0) return c;
  }
  return null;
}
