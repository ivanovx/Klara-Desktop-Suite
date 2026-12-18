// Drives a debug Sora through its VM service (see lib/src/dev_driver.dart).
//
//   dart run tool/drive.dart <vm-service-url> "<commands>"
//
// Commands, separated by ';':
//   click X Y | dbl X Y | right X Y | move X Y | down X Y | up X Y
//   drag X1 Y1 X2 Y2 | scroll X Y DY
//   key NAME [ctrl] [shift] [alt] [meta]      e.g. key Enter, key n ctrl shift
//   type TEXT | shot FILE.png | sleep MS
import 'dart:convert';
import 'dart:io';

Future<void> main(List<String> args) async {
  if (args.length < 2) {
    stderr.writeln('usage: drive.dart <vm-service-url> "<commands>"');
    exit(64);
  }
  var url = args[0].replaceFirst('http://', 'ws://');
  if (!url.endsWith('/')) url = '$url/';
  final ws = await WebSocket.connect('${url}ws');
  var id = 0;
  final pending = <int, void Function(Map<String, dynamic>)>{};
  ws.listen((msg) {
    final m = jsonDecode(msg as String) as Map<String, dynamic>;
    final cb = pending.remove(int.tryParse('${m['id']}'));
    cb?.call(m);
  });
  Future<Map<String, dynamic>> call(String method, [Map<String, dynamic> params = const {}]) {
    final f = <Map<String, dynamic>>[];
    final done = Future<Map<String, dynamic>>(() async {
      while (f.isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      return f.single;
    });
    final n = ++id;
    pending[n] = f.add;
    ws.add(jsonEncode({'jsonrpc': '2.0', 'id': n, 'method': method, 'params': params}));
    return done.timeout(const Duration(seconds: 20));
  }

  final vm = await call('getVM');
  final isolates = (vm['result']['isolates'] as List).cast<Map<String, dynamic>>();
  String? isolate;
  for (final i in isolates) {
    final info = await call('getIsolate', {'isolateId': i['id']});
    final exts = (info['result']?['extensionRPCs'] as List?) ?? const [];
    if (exts.contains('ext.klara.pointer')) isolate = i['id'] as String;
  }
  if (isolate == null) {
    stderr.writeln('no isolate with ext.klara.* (is this a debug Sora?)');
    exit(1);
  }
  Future<Map<String, dynamic>> ext(String name, Map<String, String> p) async {
    final r = await call('ext.klara.$name', {'isolateId': isolate, ...p});
    if (r['error'] != null) stderr.writeln('$name: ${r['error']}');
    return r;
  }

  Future<void> pointer(String kind, num x, num y, [int buttons = 1]) =>
      ext('pointer', {'kind': kind, 'x': '$x', 'y': '$y', 'buttons': '$buttons'});
  Future<void> pause(int ms) => Future<void>.delayed(Duration(milliseconds: ms));

  for (final raw in args[1].split(';')) {
    final p = raw.trim().split(RegExp(r'\s+'));
    if (p.isEmpty || p.first.isEmpty) continue;
    num n(int i) => num.parse(p[i]);
    switch (p.first) {
      case 'move':
        await pointer('move', n(1), n(2));
      case 'down':
        await pointer('down', n(1), n(2));
      case 'up':
        await pointer('up', n(1), n(2));
      case 'click':
        await pointer('move', n(1), n(2));
        await pointer('down', n(1), n(2));
        await pause(40);
        await pointer('up', n(1), n(2));
      case 'right':
        await pointer('move', n(1), n(2));
        await pointer('down', n(1), n(2), 2);
        await pause(40);
        await pointer('up', n(1), n(2), 2);
      case 'dbl':
        for (var i = 0; i < 2; i++) {
          await pointer('down', n(1), n(2));
          await pause(30);
          await pointer('up', n(1), n(2));
          await pause(60);
        }
      case 'drag':
        final (x1, y1, x2, y2) = (n(1), n(2), n(3), n(4));
        await pointer('move', x1, y1);
        await pointer('down', x1, y1);
        for (var i = 1; i <= 24; i++) {
          await pointer('move', x1 + (x2 - x1) * i / 24, y1 + (y2 - y1) * i / 24);
          await pause(16);
        }
        await pause(120);
        await pointer('up', x2, y2);
      case 'scroll':
        await ext('pointer', {'kind': 'scroll', 'x': p[1], 'y': p[2], 'dy': p[3]});
      case 'key':
        final mods = p.skip(2).toSet();
        await ext('key', {
          'key': p[1].replaceAll('_', ' '),
          for (final m in ['ctrl', 'shift', 'alt', 'meta']) m: '${mods.contains(m)}',
        });
      case 'type':
        final r = await ext('type', {'text': raw.trim().substring(5)});
        if (r['result'] != null) stdout.writeln('type: ${r['result']['before']} → ${r['result']['after']}');
      case 'shot':
        final r = await ext('screenshot', {});
        File(p[1]).writeAsBytesSync(base64Decode(r['result']['png'] as String));
      case 'sleep':
        await pause(n(1).toInt());
      default:
        stderr.writeln('unknown command: ${p.first}');
    }
    await pause(60);
  }
  await ws.close();
}
