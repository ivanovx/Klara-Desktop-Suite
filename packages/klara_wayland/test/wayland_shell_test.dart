import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:klara_core/klara_core.dart';
import 'package:klara_wayland/klara_wayland.dart';

const _channel = MethodChannel('klara/shell', JSONMethodCodec());

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late List<MethodCall> sent;
  late WaylandShell shell;

  Future<void> fromCompositor(String method, Object? args) async {
    final data = const JSONMethodCodec().encodeMethodCall(MethodCall(method, args));
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage('klara/shell', data, (_) {});
  }

  List<MethodCall> calls(String method) => sent.where((c) => c.method == method).toList();

  setUp(() {
    sent = [];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_channel, (call) async {
      sent.add(call);
      return call.method == 'hello' ? {'width': 1440, 'height': 900, 'scale': 1} : null;
    });
    shell = WaylandShell(
      catalog: const [
        AppEntry(id: finderAppId, name: 'Finder', iconName: 'system-file-manager', persistent: true),
        AppEntry(id: 'demo', name: 'Demo', iconName: 'x', exec: ['/bin/true']),
      ],
      pinned: const [finderAppId],
    );
  });

  tearDown(() => shell.dispose());

  test('hello is sent on start', () {
    expect(calls('hello'), hasLength(1));
  });

  test('map creates a focused window sized for the client plus title bar', () async {
    await fromCompositor('map', {'id': 7, 'appId': 'demo', 'title': 'Hi', 'width': 400, 'height': 300, 'pid': 0});
    final w = shell.windows.last;
    expect(w.appId, 'demo');
    expect(w.title, 'Hi');
    expect(w.rect.size, const Size(400, 300 + kClientTitleBarHeight));
    expect(shell.clientIdOf(w.id), 7);
    expect(shell.focusedAppId, 'demo');
    expect(shell.runningApps['demo'], AppRunState.running);
    expect(calls('focus').last.arguments, {'id': 7});
    // The client already has the size it asked for: no configure.
    expect(calls('configure'), isEmpty);
  });

  test('unknown app id registers a new app', () async {
    await fromCompositor('map', {'id': 3, 'appId': 'org.example.Foo', 'title': '', 'width': 0, 'height': 0, 'pid': 0});
    expect(shell.appById('org.example.Foo')?.name, 'Foo');
    // No size from the client: the shell picks one and configures it.
    expect(calls('configure').single.arguments, {'id': 3, 'width': 760, 'height': 470});
  });

  test('resize sends configure, zoom sends state', () async {
    await fromCompositor('map', {'id': 1, 'appId': 'demo', 'title': 'a', 'width': 400, 'height': 300, 'pid': 0});
    final w = shell.windows.last;
    shell.resizeWindow(w.id, w.rect.topLeft & const Size(500, 400));
    expect(calls('configure').last.arguments, {'id': 1, 'width': 500, 'height': (400 - kClientTitleBarHeight).round()});
    shell.toggleZoom(w.id);
    expect(calls('state').last.arguments, {'id': 1, 'maximized': true, 'fullscreen': false});
  });

  test('close asks the client; unmap removes the window and the app', () async {
    await fromCompositor('map', {'id': 5, 'appId': 'org.example.Bar', 'title': 'b', 'width': 300, 'height': 200, 'pid': 0});
    final w = shell.windows.last;
    shell.closeWindow(w.id);
    expect(shell.windowById(w.id), isNotNull);
    expect(calls('close').single.arguments, {'id': 5});
    await fromCompositor('unmap', {'id': 5});
    expect(shell.windowById(w.id), isNull);
    expect(shell.runningApps.containsKey('org.example.Bar'), isFalse);
    expect(shell.focusedAppId, finderAppId);
    expect(calls('focus').last.arguments, {'id': null});
  });

  test('client requests map to shell actions', () async {
    await fromCompositor('map', {'id': 2, 'appId': 'demo', 'title': 'a', 'width': 400, 'height': 300, 'pid': 0});
    final id = shell.windows.last.id;
    await fromCompositor('requestFullscreen', {'id': 2});
    expect(shell.windowById(id)!.fullscreen, isTrue);
    await fromCompositor('title', {'id': 2, 'title': 'new', 'appId': 'demo'});
    expect(shell.windowById(id)!.title, 'new');
    await fromCompositor('requestMinimize', {'id': 2});
    expect(shell.windowById(id)!.minimized, isTrue);
    expect(calls('focus').last.arguments, {'id': null});
  });

  test('geometry the client chose on its own is adopted', () async {
    await fromCompositor('map', {'id': 9, 'appId': 'demo', 'title': 'a', 'width': 400, 'height': 300, 'pid': 0});
    final id = shell.windows.last.id;
    await fromCompositor('geometry', {'id': 9, 'width': 420, 'height': 310});
    expect(shell.windowById(id)!.rect.size, const Size(420, 310 + kClientTitleBarHeight));
  });
}
