import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Why a login did not work.
class LoginException implements Exception {
  const LoginException(this.message, {this.wrongPassword = false});

  final String message;
  final bool wrongPassword;

  @override
  String toString() => message;
}

/// Talks to greetd, which checks the password with PAM and starts the
/// session as the person who logged in. Every message is a 32-bit length in
/// the machine's byte order and JSON (greetd-ipc(7)).
class GreetdClient {
  GreetdClient(this.socketPath);

  /// `$GREETD_SOCK`, null when not started by greetd.
  static GreetdClient? fromEnvironment([Map<String, String>? env]) {
    final p = (env ?? Platform.environment)['GREETD_SOCK'] ?? '';
    return p.isEmpty ? null : GreetdClient(p);
  }

  final String socketPath;

  /// Checks [password] and has greetd start [command] once the login screen
  /// exits. Throws [LoginException].
  Future<void> login(String user, String password, {required List<String> command, List<String> environment = const []}) async {
    final Socket socket;
    try {
      socket = await Socket.connect(InternetAddress(socketPath, type: InternetAddressType.unix), 0);
    } on SocketException {
      throw const LoginException('The login service is not running.');
    }
    final replies = StreamIterator(_frames(socket));
    Future<Map<String, Object?>> call(Map<String, Object?> m) async {
      final body = utf8.encode(jsonEncode(m));
      socket
        ..add((ByteData(4)..setUint32(0, body.length, Endian.host)).buffer.asUint8List())
        ..add(body);
      if (!await replies.moveNext()) throw const LoginException('The login service went away.');
      return replies.current;
    }

    try {
      var answered = false;
      var r = await call({'type': 'create_session', 'username': user});
      while (r['type'] == 'auth_message') {
        String? answer;
        switch (r['auth_message_type']) {
          case 'secret' when !answered:
            answered = true;
            answer = password;
          case 'info' || 'error':
            break; // acknowledged without an answer
          default:
            // A second factor or a forced password change.
            await call({'type': 'cancel_session'});
            throw LoginException('This account needs another kind of login (${r['auth_message']}).');
        }
        r = await call({'type': 'post_auth_message_response', 'response': answer});
      }
      if (r['type'] == 'error') {
        await call({'type': 'cancel_session'});
        throw r['error_type'] == 'auth_error'
            ? const LoginException('The password is wrong.', wrongPassword: true)
            : LoginException(r['description'] as String? ?? 'Login failed.');
      }
      r = await call({'type': 'start_session', 'cmd': command, 'env': environment});
      if (r['type'] != 'success') throw LoginException(r['description'] as String? ?? 'The session cannot be started.');
    } on SocketException {
      throw const LoginException('The login service went away.');
    } finally {
      await replies.cancel();
      socket.destroy();
    }
  }

  static Stream<Map<String, Object?>> _frames(Stream<Uint8List> input) async* {
    var buffer = Uint8List(0);
    await for (final data in input) {
      buffer = Uint8List(buffer.length + data.length)
        ..setAll(0, buffer)
        ..setAll(buffer.length, data);
      while (buffer.length >= 4) {
        final n = ByteData.sublistView(buffer).getUint32(0, Endian.host);
        if (n > 1 << 20) return;
        if (buffer.length < 4 + n) break;
        yield (jsonDecode(utf8.decode(Uint8List.sublistView(buffer, 4, 4 + n))) as Map).cast<String, Object?>();
        buffer = Uint8List.sublistView(buffer, 4 + n);
      }
    }
  }
}
