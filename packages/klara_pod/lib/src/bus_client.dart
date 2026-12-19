import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// A failed request, with the provider's stable [code].
class BusException implements Exception {
  const BusException(this.code, this.message, [this.detail]);

  final String code;
  final String message;
  final Map<String, Object?>? detail;

  @override
  String toString() => '$code: $message';
}

/// One connection to ttbusd. Frames are a 4-byte big-endian length and a
/// JSON message (see `Pod/internal/bus/wire.go`).
class BusClient {
  BusClient._(this._socket, this._onNotice) {
    _socket.listen(_onData, onDone: _closed, onError: (Object _) => _closed(), cancelOnError: true);
    // Write errors also end up here; the read side reports the close.
    _socket.done.then((_) {}, onError: (Object _) {});
  }

  static const maxFrame = 1 << 20;

  static String socketPath([Map<String, String>? environment]) {
    final env = environment ?? Platform.environment;
    final p = env['TTBUS_SOCK'] ?? '';
    return p.isNotEmpty ? p : '${env['XDG_RUNTIME_DIR'] ?? '/run/user/0'}/ttbus.sock';
  }

  static Future<BusClient> connect(String path, void Function(String topic, Object? payload) onNotice) async =>
      BusClient._(await Socket.connect(InternetAddress(path, type: InternetAddressType.unix), 0), onNotice);

  final Socket _socket;
  final void Function(String topic, Object? payload) _onNotice;
  final Map<int, Completer<Object?>> _waiting = {};
  final Completer<void> _done = Completer();
  Uint8List _buffer = Uint8List(0);
  int _next = 0;

  /// Completes when the connection is gone.
  Future<void> get done => _done.future;

  void _onData(Uint8List data) {
    final all = Uint8List(_buffer.length + data.length)
      ..setAll(0, _buffer)
      ..setAll(_buffer.length, data);
    var at = 0;
    while (all.length - at >= 4) {
      final n = ByteData.sublistView(all, at).getUint32(0);
      if (n > maxFrame) {
        close();
        return;
      }
      if (all.length - at - 4 < n) break;
      _onMessage(jsonDecode(utf8.decode(Uint8List.sublistView(all, at + 4, at + 4 + n))) as Map<String, Object?>);
      at += 4 + n;
    }
    _buffer = Uint8List.sublistView(all, at);
  }

  void _onMessage(Map<String, Object?> m) {
    switch (m['type']) {
      case 'notice':
        _onNotice(m['topic'] as String? ?? '', m['payload']);
      case 'reply':
        _waiting.remove(m['id'])?.complete(m['payload']);
      case 'error':
        final e = (m['error'] as Map?)?.cast<String, Object?>() ?? const {};
        _waiting.remove(m['id'])?.completeError(BusException(
            e['code'] as String? ?? 'internal', e['message'] as String? ?? '', (e['detail'] as Map?)?.cast<String, Object?>()));
    }
  }

  void _closed() {
    if (_done.isCompleted) return;
    _done.complete();
    _socket.destroy();
    for (final c in _waiting.values) {
      c.completeError(const BusException('closed', 'The app service went away.'));
    }
    _waiting.clear();
  }

  void _send(Map<String, Object?> m) {
    final body = utf8.encode(jsonEncode(m));
    final head = ByteData(4)..setUint32(0, body.length);
    _socket
      ..add(head.buffer.asUint8List())
      ..add(body);
  }

  Future<Object?> _call(Map<String, Object?> m) {
    if (_done.isCompleted) return Future.error(const BusException('closed', 'The app service went away.'));
    final id = ++_next;
    final c = _waiting[id] = Completer<Object?>();
    _send({...m, 'id': id});
    return c.future;
  }

  Future<Object?> request(String topic, [Map<String, Object?> payload = const {}]) =>
      _call({'type': 'request', 'topic': topic, 'scope': 'session', 'payload': payload});

  Future<void> subscribe(List<String> patterns) => _call({
        'type': 'subscribe',
        'payload': {'patterns': patterns},
      });

  void notice(String topic, Map<String, Object?> payload) {
    if (!_done.isCompleted) _send({'type': 'notice', 'topic': topic, 'scope': 'session', 'payload': payload});
  }

  void close() => _closed();
}
