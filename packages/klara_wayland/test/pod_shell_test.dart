import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:klara_core/klara_core.dart';
import 'package:klara_pod/klara_pod.dart';
import 'package:klara_pod/testing.dart';
import 'package:klara_wayland/klara_wayland.dart';

const _channel = MethodChannel('klara/shell', JSONMethodCodec());

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late List<MethodCall> sent;
  late FakeAppd appd;
  late PodService pods;
  late WaylandShell shell;
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  Future<void> fromCompositor(String method, Object? args) =>
      messenger.handlePlatformMessage('klara/shell', const JSONMethodCodec().encodeMethodCall(MethodCall(method, args)), (_) {});

  setUp(() async {
    sent = [];
    messenger.setMockMethodCallHandler(_channel, (c) async {
      sent.add(c);
      return null;
    });
    appd = await FakeAppd.start();
    appd.apps = [
      {'package_id': 'org.x-paint', 'name': 'Paint', 'file_path': '/a/p.AppImage'},
    ];
    pods = PodService(socket: appd.socket);
    shell = WaylandShell(
      catalog: const [AppEntry(id: finderAppId, name: 'Finder', iconName: 'f', persistent: true)],
      pinned: const [finderAppId],
      pods: pods,
      quitGrace: const Duration(milliseconds: 30),
    );
    await eventually(() => shell.appById('pod.org.x-paint') != null);
  });
  tearDown(() async {
    shell.dispose();
    pods.dispose();
    await appd.close();
  });

  Future<void> start() async {
    shell.launch('pod.org.x-paint');
    expect(shell.runningApps['pod.org.x-paint'], AppRunState.launching);
    await eventually(() => appd.requests.any((r) => r.$1 == 'app.launch'));
    appd.publish('app.bound', {'package_id': 'org.x-paint', 'instance_id': 'ab12'});
    await eventually(() => pods.app('org.x-paint')!.isRunning);
    await fromCompositor('map', {
      'id': 4, 'appId': 'whatever', 'title': 'P', 'width': 300, 'height': 200, 'pid': 1, //
      'cgroup': '/user.slice/app.slice/app-klara.pod-org.x-paint-ab12.scope',
    });
  }

  test('the cgroup, not the app id, says whose window it is', () async {
    await start();
    final w = shell.windows.last;
    expect(w.appId, 'pod.org.x-paint');
    expect(shell.runningApps['pod.org.x-paint'], AppRunState.running);
    await eventually(() => appd.notices.isNotEmpty);
    expect(appd.notices.single.$1, 'window.opened');
    expect(appd.notices.single.$2, {'window_id': w.id, 'package_id': 'org.x-paint', 'instance_id': 'ab12'});
  });

  test('quit closes windows first, then ends what stays', () async {
    await start();
    shell.quit('pod.org.x-paint');
    expect(sent.any((c) => c.method == 'close'), isTrue);
    expect(appd.requests.any((r) => r.$1 == 'app.stop'), isFalse);
    await fromCompositor('unmap', {'id': 4});
    await eventually(() => appd.requests.any((r) => r.$1 == 'app.stop'));
    appd.publish('app.exited', {'package_id': 'org.x-paint', 'instance_id': 'ab12'});
    await eventually(() => !shell.runningApps.containsKey('pod.org.x-paint'));
  });

  test('a failed start stops the bounce; uninstalling removes it from the Dock', () async {
    shell.setPinned('pod.org.x-paint', true);
    shell.launch('pod.org.x-paint');
    appd.publish('app.launch_failed', {'package_id': 'org.x-paint', 'reason': 'exited', 'detail': 'x'});
    await eventually(() => !shell.runningApps.containsKey('pod.org.x-paint'));
    appd.publish('catalog.app_removed', {'package_id': 'org.x-paint'});
    await eventually(() => shell.appById('pod.org.x-paint') == null);
    expect(shell.pinnedAppIds, [finderAppId]);
  });

  test('Launchpad and dialogs take the keyboard from the client', () async {
    await start();
    List<MethodCall> focus() => sent.where((c) => c.method == 'focus').toList();
    expect(focus().last.arguments, {'id': 4});
    shell.setLaunchpad(true);
    expect(focus().last.arguments, {'id': null});
    shell.setLaunchpad(false);
    expect(focus().last.arguments, {'id': 4});
    shell.setModal('x', true);
    expect(focus().last.arguments, {'id': null});
  });
}
