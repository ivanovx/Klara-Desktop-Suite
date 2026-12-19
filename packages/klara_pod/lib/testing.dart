/// A ttbusd + appd stand-in for tests.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'src/bus_client.dart';

export 'src/bus_client.dart' show BusException;

class FakeAppd {
  FakeAppd._(this._dir, this._server) {
    _server.listen((s) {
      _peers.add(s);
      var buffer = <int>[];
      s.listen((data) {
        buffer.addAll(data);
        while (buffer.length >= 4) {
          final n = ByteData.sublistView(Uint8List.fromList(buffer.sublist(0, 4))).getUint32(0);
          if (buffer.length < 4 + n) break;
          final m = jsonDecode(utf8.decode(buffer.sublist(4, 4 + n))) as Map<String, Object?>;
          buffer = buffer.sublist(4 + n);
          _message(s, m);
        }
      }, onDone: () => _peers.remove(s), onError: (Object _) {});
    });
  }

  static Future<FakeAppd> start() async {
    final dir = Directory.systemTemp.createTempSync('klara_pod_');
    return FakeAppd._(dir, await ServerSocket.bind(InternetAddress('${dir.path}/bus', type: InternetAddressType.unix), 0));
  }

  final Directory _dir;
  final ServerSocket _server;
  final List<Socket> _peers = [];

  String get socket => '${_dir.path}/bus';
  List<Map<String, Object?>> apps = [];
  final List<(String, Map<String, Object?>)> requests = [];
  final List<(String, Map<String, Object?>)> notices = [];

  /// Answers a request other than app.list; throw [BusException] to fail it.
  Object? Function(String topic, Map<String, Object?> payload) onRequest = (_, _) => const <String, Object?>{};

  void _message(Socket s, Map<String, Object?> m) {
    final payload = (m['payload'] as Map?)?.cast<String, Object?>() ?? const <String, Object?>{};
    final topic = m['topic'] as String? ?? '';
    if (m['type'] == 'notice') {
      notices.add((topic, payload));
      return;
    }
    try {
      Object? out;
      if (m['type'] == 'request') {
        if (topic == 'app.list') {
          out = {'apps': apps};
        } else {
          requests.add((topic, payload));
          out = onRequest(topic, payload);
        }
      }
      _send(s, {'type': 'reply', 'id': m['id'], 'payload': out});
    } on BusException catch (e) {
      _send(s, {'type': 'error', 'id': m['id'], 'error': {'code': e.code, 'message': e.message, 'detail': e.detail}});
    }
  }

  void publish(String topic, Map<String, Object?> payload) {
    for (final s in _peers) {
      _send(s, {'type': 'notice', 'topic': topic, 'payload': payload});
    }
  }

  void _send(Socket s, Map<String, Object?> m) {
    final body = utf8.encode(jsonEncode(m));
    s
      ..add((ByteData(4)..setUint32(0, body.length)).buffer.asUint8List())
      ..add(body);
  }

  void dropConnections() {
    for (final s in [..._peers]) {
      s.destroy();
    }
  }

  Future<void> close() async {
    dropConnections();
    await _server.close();
    _dir.deleteSync(recursive: true);
  }
}

/// Waits (in real time) until [ok].
Future<void> eventually(bool Function() ok, {String what = 'condition'}) async {
  final end = DateTime.now().add(const Duration(seconds: 5));
  while (!ok()) {
    if (DateTime.now().isAfter(end)) throw TimeoutException('never happened: $what');
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}
