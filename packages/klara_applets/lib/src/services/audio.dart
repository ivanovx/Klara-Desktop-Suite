import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import '../applet.dart';

/// A speaker, headphones or a microphone.
@immutable
class AudioDevice {
  const AudioDevice({required this.index, required this.name, required this.description, required this.volumes, required this.muted});

  final int index;
  final String name;
  final String description;

  /// Per channel, 0x10000 = 100 %.
  final List<int> volumes;
  final bool muted;

  /// 0..1 as on the slider; louder than 100 % counts as 1.
  double get level => volumes.isEmpty ? 0 : (volumes.reduce(math.max) / 0x10000).clamp(0.0, 1.0);
}

/// Volume, mute and device choice, over PulseAudio's native protocol.
/// PipeWire speaks it too (`pipewire-pulse`), so one client serves both and
/// needs no command line tools.
class AudioService extends ChangeNotifier {
  AudioService({String? socket, this.retry = const Duration(seconds: 5)}) : _path = socket ?? defaultSocket() {
    _connect();
  }

  static String defaultSocket() {
    final env = Platform.environment;
    for (final s in (env['PULSE_SERVER'] ?? '').split(' ')) {
      if (s.startsWith('unix:')) return s.substring(5);
      if (s.startsWith('/')) return s;
    }
    return '${env['PULSE_RUNTIME_PATH'] ?? '${env['XDG_RUNTIME_DIR'] ?? '/run/user/1000'}/pulse'}/native';
  }

  final String _path;
  final Duration retry;
  Socket? _socket;
  Timer? _again;
  bool _disposed = false;
  int _tag = 0;
  final Map<int, Completer<_Reader>> _calls = {};
  final BytesBuilder _in = BytesBuilder(copy: false);

  bool _ready = false;
  List<AudioDevice> _sinks = const [], _sources = const [];
  String _defaultSink = '', _defaultSource = '';
  bool _reading = false, _readAgain = false;

  /// Levels on their way to the server, by (is output, index).
  final Map<(bool, int), double> _wanted = {};
  final Set<(bool, int)> _sending = {};

  bool get running => _ready;
  List<AudioDevice> get outputs => _sinks;
  List<AudioDevice> get inputs => _sources;
  AudioDevice? get output => _pick(_sinks, _defaultSink);
  AudioDevice? get input => _pick(_sources, _defaultSource);

  static AudioDevice? _pick(List<AudioDevice> l, String name) => l.where((d) => d.name == name).firstOrNull ?? l.firstOrNull;

  // ── connection ───────────────────────────────────────────────────────────

  Future<void> _connect() async {
    try {
      final s = await Socket.connect(InternetAddress(_path, type: InternetAddressType.unix), 0);
      if (_disposed) return s.destroy();
      _socket = s;
      s.listen(_onData, onError: (Object _) => _lost(), onDone: _lost, cancelOnError: true);
      s.done.catchError((Object _) {});
      await _call(_cmdAuth, (w) => w
        ..u32(_protocol)
        ..bytes(_cookie()));
      await _call(_cmdSetClientName, (w) => w.proplist({'application.name': 'Klara'}));
      // sinks, sources and the server's defaults
      await _call(_cmdSubscribe, (w) => w.u32(0x1 | 0x2 | 0x80));
      await _read();
    } catch (_) {
      _lost();
    }
  }

  /// The server knows us by our user id; the cookie is for servers that
  /// insist on it.
  static Uint8List _cookie() {
    final env = Platform.environment;
    final config = env['XDG_CONFIG_HOME'] ?? '${env['HOME']}/.config';
    for (final p in [env['PULSE_COOKIE'], '$config/pulse/cookie', '${env['HOME']}/.pulse-cookie']) {
      if (p == null) continue;
      try {
        final b = File(p).readAsBytesSync();
        if (b.length == 256) return b;
      } on FileSystemException {
        continue;
      }
    }
    return Uint8List(256);
  }

  void _lost() {
    _socket?.destroy();
    _socket = null;
    _in.clear();
    for (final c in _calls.values.toList()) {
      c.completeError(const AppletException('The sound service stopped.'));
    }
    _calls.clear();
    if (_disposed) return;
    if (_ready) {
      _ready = false;
      _sinks = _sources = const [];
      notifyListeners();
    }
    _again?.cancel();
    _again = Timer(retry, _connect);
  }

  Future<_Reader> _call(int command, void Function(_Writer w) args) {
    final s = _socket;
    if (s == null) return Future.error(const AppletException('The sound service is not running.'));
    final tag = _tag++;
    final w = _Writer()
      ..u32(command)
      ..u32(tag);
    args(w);
    final body = w.take();
    final head = ByteData(20)
      ..setUint32(0, body.length)
      ..setUint32(4, 0xffffffff); // a command, not sound
    s
      ..add(head.buffer.asUint8List())
      ..add(body);
    return (_calls[tag] = Completer()).future;
  }

  void _onData(Uint8List data) {
    _in.add(data);
    var b = _in.takeBytes();
    while (b.length >= 20) {
      final n = ByteData.sublistView(b).getUint32(0);
      if (n > 16 << 20) return _lost();
      if (b.length < 20 + n) break;
      try {
        _onPacket(_Reader(Uint8List.sublistView(b, 20, 20 + n)));
      } on FormatException catch (e) {
        debugPrint('[Sound] $e');
        return _lost();
      }
      b = Uint8List.sublistView(b, 20 + n);
    }
    _in.add(b);
  }

  void _onPacket(_Reader r) {
    final command = r.u32(), tag = r.u32();
    switch (command) {
      case 0:
        final code = r.u32();
        _calls.remove(tag)?.completeError(AppletException(code == 1 ? 'You are not allowed to use the sound service.' : 'The sound service said no (error $code).'));
      case 2:
        _calls.remove(tag)?.complete(r);
      case _cmdEvent:
        _read();
    }
  }

  // ── state ────────────────────────────────────────────────────────────────

  Future<void> _read() async {
    // Events come in bursts; one read after the last is enough.
    if (_reading) {
      _readAgain = true;
      return;
    }
    _reading = true;
    try {
      do {
        _readAgain = false;
        final info = await _call(_cmdServerInfo, (_) {});
        info
          ..text()
          ..text()
          ..text()
          ..text()
          ..skipSpec();
        final sink = info.text() ?? '', source = info.text() ?? '';
        final sinks = _devices(await _call(_cmdSinks, (_) {}));
        final sources = _devices(await _call(_cmdSources, (_) {}));
        _defaultSink = sink;
        _defaultSource = source;
        _sinks = [for (final d in sinks) _mine(true, d)];
        _sources = [for (final d in sources) _mine(false, d)];
        _ready = true;
        notifyListeners();
      } while (_readAgain);
    } catch (e) {
      if (_socket != null && e is! AppletException) {
        debugPrint('[Sound] $e');
        _lost();
      }
    } finally {
      _reading = false;
    }
  }

  /// While a slider moves, what it says counts, not the echo of a moment ago.
  AudioDevice _mine(bool out, AudioDevice d) {
    final key = (out, d.index);
    if (!_wanted.containsKey(key) && !_sending.contains(key)) return d;
    return (out ? _sinks : _sources).where((x) => x.index == d.index).firstOrNull ?? d;
  }

  /// pa_sink_info and pa_source_info look alike on the wire.
  static List<AudioDevice> _devices(_Reader r) {
    final list = <AudioDevice>[];
    while (!r.atEnd) {
      final index = r.u32(), name = r.text() ?? '', description = r.text() ?? '';
      r
        ..skipSpec()
        ..skipMap()
        ..u32(); // module
      final volumes = r.volumes();
      final muted = r.boolean();
      final monitorOf = r.u32();
      r
        ..text()
        ..usec() // latency
        ..text() // driver
        ..u32(); // flags
      final props = r.proplist();
      r
        ..usec()
        ..volume()
        ..u32() // state
        ..u32() // steps
        ..u32(); // card
      // What a speaker plays can be recorded, but it is no microphone.
      // For a sink this field is its monitor, so only the class decides.
      if (props['device.class'] == 'monitor' || (name.endsWith('.monitor') && monitorOf != 0xffffffff)) continue;
      list.add(AudioDevice(index: index, name: name, description: description.isEmpty ? name : description, volumes: volumes, muted: muted));
    }
    return list;
  }

  // ── actions ──────────────────────────────────────────────────────────────

  void _replace(bool out, AudioDevice d) {
    final l = [for (final x in out ? _sinks : _sources) x.index == d.index ? d : x];
    out ? _sinks = l : _sources = l;
    notifyListeners();
  }

  Future<void> setLevel(AudioDevice d, double level, {bool input = false}) async {
    final key = (!input, d.index);
    _wanted[key] = level.clamp(0.0, 1.0);
    _replace(!input, AudioDevice(index: d.index, name: d.name, description: d.description, volumes: _scale(d.volumes, level), muted: d.muted));
    if (!_sending.add(key)) return; // the running call takes the latest
    try {
      while (_wanted.containsKey(key)) {
        final v = _scale(d.volumes, _wanted.remove(key)!);
        await _call(input ? _cmdSourceVolume : _cmdSinkVolume, (w) => w
          ..u32(d.index)
          ..text(null)
          ..volumes(v));
      }
    } finally {
      _wanted.remove(key);
      _sending.remove(key);
    }
  }

  /// Keeps the balance between the channels.
  static List<int> _scale(List<int> v, double level) {
    final target = (level.clamp(0.0, 1.0) * 0x10000).round();
    final top = v.isEmpty ? 0 : v.reduce(math.max);
    return [for (final x in v) top == 0 ? target : (x * target / top).round()];
  }

  Future<void> setMuted(AudioDevice d, bool muted, {bool input = false}) async {
    await _call(input ? _cmdSourceMute : _cmdSinkMute, (w) => w
      ..u32(d.index)
      ..text(null)
      ..boolean(muted));
    _replace(!input, AudioDevice(index: d.index, name: d.name, description: d.description, volumes: d.volumes, muted: muted));
  }

  /// New sound goes to [d], and what plays now moves there too.
  Future<void> use(AudioDevice d, {bool input = false}) async {
    await _call(input ? _cmdDefaultSource : _cmdDefaultSink, (w) => w.text(d.name));
    if (!input) {
      final r = await _call(_cmdSinkInputs, (_) {});
      while (!r.atEnd) {
        final stream = r.u32();
        r
          ..text()
          ..u32() // module
          ..u32(); // client
        final on = r.u32();
        r
          ..skipSpec()
          ..skipMap()
          ..volumes()
          ..usec()
          ..usec()
          ..text()
          ..text()
          ..boolean()
          ..proplist();
        if (on == d.index) continue;
        // Some streams are tied to their device; they stay.
        await _call(_cmdMoveSinkInput, (w) => w
          ..u32(stream)
          ..u32(d.index)
          ..text(null)).then((_) {}, onError: (Object _) {});
      }
    }
    await _read();
  }

  @override
  void dispose() {
    _disposed = true;
    _again?.cancel();
    _lost();
    super.dispose();
  }
}

// Version 15 has all we use and the shortest records.
const _protocol = 15;
const _cmdAuth = 8, _cmdSetClientName = 9, _cmdServerInfo = 20, _cmdSinks = 22, _cmdSources = 24, _cmdSinkInputs = 30;
const _cmdSubscribe = 35, _cmdSinkVolume = 36, _cmdSourceVolume = 38, _cmdSinkMute = 39, _cmdSourceMute = 40;
const _cmdDefaultSink = 44, _cmdDefaultSource = 45, _cmdEvent = 66, _cmdMoveSinkInput = 67;

/// Writes a PulseAudio "tagstruct": every value has its type in front.
class _Writer {
  final _b = BytesBuilder();

  Uint8List take() => _b.takeBytes();

  void _raw(int v) => _b.add((ByteData(4)..setUint32(0, v)).buffer.asUint8List());

  void u32(int v) {
    _b.addByte(0x4c); // L
    _raw(v);
  }

  void text(String? s) {
    if (s == null) return _b.addByte(0x4e); // N
    _b
      ..addByte(0x74) // t
      ..add(utf8.encode(s))
      ..addByte(0);
  }

  void bytes(Uint8List v) {
    _b.addByte(0x78); // x
    _raw(v.length);
    _b.add(v);
  }

  void boolean(bool v) => _b.addByte(v ? 0x31 : 0x30);

  void volumes(List<int> v) {
    _b
      ..addByte(0x76) // v
      ..addByte(v.length);
    v.forEach(_raw);
  }

  void proplist(Map<String, String> m) {
    _b.addByte(0x50); // P
    m.forEach((k, v) {
      final b = Uint8List.fromList([...utf8.encode(v), 0]);
      text(k);
      u32(b.length);
      bytes(b);
    });
    text(null);
  }
}

class _Reader {
  _Reader(this._b) : _d = ByteData.sublistView(_b);

  final Uint8List _b;
  final ByteData _d;
  int _at = 0;

  bool get atEnd => _at >= _b.length;

  int _byte() {
    if (atEnd) throw const FormatException('short sound packet');
    return _b[_at++];
  }

  void _tag(int t) {
    final got = _byte();
    if (got != t) throw FormatException('expected ${String.fromCharCode(t)}, got ${String.fromCharCode(got)}');
  }

  int _raw() {
    if (_at + 4 > _b.length) throw const FormatException('short sound packet');
    final v = _d.getUint32(_at);
    _at += 4;
    return v;
  }

  int u32() {
    _tag(0x4c);
    return _raw();
  }

  String? text() {
    final t = _byte();
    if (t == 0x4e) return null;
    if (t != 0x74) throw const FormatException('expected a text');
    final end = _b.indexOf(0, _at);
    if (end < 0) throw const FormatException('text without end');
    final s = utf8.decode(Uint8List.sublistView(_b, _at, end), allowMalformed: true);
    _at = end + 1;
    return s;
  }

  bool boolean() => switch (_byte()) { 0x31 => true, 0x30 => false, _ => throw const FormatException('expected yes or no') };

  void usec() {
    _tag(0x55); // U
    _at += 8;
  }

  void volume() {
    _tag(0x56); // V
    _at += 4;
  }

  void skipSpec() {
    _tag(0x61); // a
    _at += 6;
  }

  void skipMap() {
    _tag(0x6d); // m
    final n = _byte(); // moves _at itself
    _at += n;
  }

  List<int> volumes() {
    _tag(0x76); // v
    final n = _byte();
    return [for (var i = 0; i < n; i++) _raw()];
  }

  Map<String, String> proplist() {
    _tag(0x50); // P
    final m = <String, String>{};
    for (var k = text(); k != null; k = text()) {
      u32();
      _tag(0x78);
      final n = _raw();
      if (_at + n > _b.length) throw const FormatException('short sound packet');
      m[k] = utf8.decode(Uint8List.sublistView(_b, _at, _at + math.max(0, n - 1)), allowMalformed: true);
      _at += n;
    }
    return m;
  }
}
