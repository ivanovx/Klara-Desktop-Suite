import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:klara_core/klara_core.dart';
import 'package:klara_ui/klara_ui.dart';
import 'package:klara_wayland/klara_wayland.dart';
import 'package:sora/src/window_layer.dart';

void main() {
  const channel = MethodChannel('klara/shell', JSONMethodCodec());

  testWidgets('one title bar: the program\'s own or ours', (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    final shell = WaylandShell(catalog: const [AppEntry(id: finderAppId, name: 'Finder', iconName: 'x', persistent: true)], pinned: const []);
    shell.minimizeWindow(shell.windows.single.id);
    Future<void> fromClient(String method, Map<String, Object?> a) async {
      await messenger.handlePlatformMessage('klara/shell', const JSONMethodCodec().encodeMethodCall(MethodCall(method, a)), (_) {});
      await tester.pump();
    }

    Future<void> show({bool reveal = false}) => tester.pumpWidget(Directionality(
          textDirection: TextDirection.ltr,
          child: ListenableBuilder(
            listenable: shell,
            builder: (_, __) => WindowLayer(
              shell: shell,
              revealTitle: reveal,
              clientBody: (w, live) => ClientSurface(clientId: shell.clientIdOf(w.id) ?? 0, layout: shell.layout, live: live),
            ),
          ),
        ));
    await show();
    await fromClient('map', {'id': 1, 'appId': 'a', 'title': 'Files', 'width': 500, 'height': 300, 'ownTitle': true});
    await tester.pump(const Duration(seconds: 2));
    expect(find.byType(TrafficLights), findsNothing);
    expect(tester.getSize(find.byType(ClientSurface)), const Size(500, 300));

    await fromClient('frame', {'id': 1, 'ownTitle': false});
    expect(find.byType(TrafficLights), findsOneWidget);
    expect(tester.getSize(find.byType(ClientSurface)), const Size(500, 300 - kClientTitleBarHeight));

    // Fullscreen is all content; the title bar comes when it is called for.
    await fromClient('requestFullscreen', {'id': 1, 'on': true});
    await tester.pump(const Duration(seconds: 3));
    expect(tester.getSize(find.byType(ClientSurface)), shell.screenSize);
    expect(tester.getBottomLeft(find.byType(TrafficLights)).dy, lessThan(0));
    await show(reveal: true);
    await tester.pump(const Duration(seconds: 1));
    expect(tester.getTopLeft(find.byType(TrafficLights)).dy, greaterThan(KlaraTokens.paneHeight));

    // Gone: it fades out as it was, not as another kind of window.
    await fromClient('unmap', {'id': 1});
    expect(find.byType(ClientSurface), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(find.byType(ClientSurface), findsNothing);
    await tester.pumpWidget(const SizedBox());
    shell.dispose();
  });
}
