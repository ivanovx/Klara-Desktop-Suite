import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:klara_wayland/klara_wayland.dart';

const _green = [0, 255, 0, 255]; // BGRA

void main() {
  late ClientPictures pictures;
  late ClientLayout layout;
  late List<Map<String, Object?>> sent;
  late List<GlassOnScreen> glass;
  late Map<int, int> rank;
  late List<Rect> above;
  late List<int> removed;
  var pointer = true;

  void setUpLayout(WidgetTester tester) {
    sent = [];
    glass = [];
    rank = {1: 0, 2: 1};
    above = [];
    pointer = true;
    removed = [];
    pictures = ClientPictures(onRemoved: removed.add);
    layout = ClientLayout(
      onLayout: sent.add,
      order: (id) => rank[id] ?? -1,
      pictures: pictures,
      rankOfWindow: (id) => rank[id] ?? -1,
      framesAbove: (_) => above,
      takesPointer: () => pointer,
    )..glass = () => glass;
    addTearDown(() {
      layout.dispose();
      pictures.dispose();
    });
  }

  /// What the compositor does; returns when Sora answered.
  Future<void> picture(WidgetTester tester, int id, {required int serial, int w = 200, int h = 100}) async {
    final m = ByteData(32 + w * h * 4);
    for (final (i, v) in [id, serial, w, h, 1].indexed) {
      m.setUint32(i * 4, v, Endian.host);
    }
    for (var i = 32; i < m.lengthInBytes; i++) {
      m.setUint8(i, _green[i % 4]);
    }
    await tester.runAsync(() async {
      unawaited(tester.binding.defaultBinaryMessenger.handlePlatformMessage(ClientPictures.channel, m, null));
      await pictures.of(id).reach(serial);
    });
    await tester.pump();
    await tester.pump();
  }

  /// The same with a GPU: only a header, the content is in the texture.
  Future<void> texture(WidgetTester tester, int id, {required int serial, int w = 200, int h = 100}) async {
    final m = ByteData(32);
    for (final (i, v) in [id, serial, w, h, 1, 1].indexed) {
      m.setUint32(i * 4, v, Endian.host);
    }
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(ClientPictures.channel, m, null);
    await tester.pump();
    await tester.pump();
  }

  Widget client(int id, Rect rect, ValueListenable<bool> live) => Positioned.fromRect(
        rect: rect,
        child: ClientSurface(clientId: id, layout: layout, live: live),
      );

  Future<void> show(WidgetTester tester, List<Widget> clients) =>
      tester.pumpWidget(Directionality(textDirection: TextDirection.ltr, child: Stack(children: clients)));

  RenderClientSurface surface(WidgetTester tester, int id) => tester.renderObject(
        find.byWidgetPredicate((w) => w is ClientSurface && w.clientId == id),
      );

  final live = ValueNotifier(true), moving = ValueNotifier(false);

  testWidgets('a settled window is a hole and costs no picture', (tester) async {
    setUpLayout(tester);
    await show(tester, [client(1, const Rect.fromLTWH(10, 20, 200, 100), live)]);
    expect(surface(tester, 1).isHole, isTrue);
    expect(sent.last['windows'], [
      {'id': 1, 'x': 10, 'y': 20, 'w': 200, 'h': 100},
    ]);
    expect(sent.last['draw'], isEmpty);
  });

  testWidgets('a moving window is painted and not placed', (tester) async {
    setUpLayout(tester);
    await show(tester, [client(1, const Rect.fromLTWH(10, 20, 200, 100), moving)]);
    expect(sent.last['windows'], isEmpty);
    expect(sent.last['draw'], [
      {'id': 1, 'slow': false},
    ]);
    await picture(tester, 1, serial: 1);
    expect(surface(tester, 1), paints..rect()..drawImageRect(destination: const Rect.fromLTWH(0, 0, 200, 100)));
  });

  testWidgets('below glass the hole stays until the picture is there', (tester) async {
    setUpLayout(tester);
    glass = [(rect: const Rect.fromLTWH(0, 90, 300, 100), windowId: null)];
    await show(tester, [client(1, const Rect.fromLTWH(10, 20, 200, 100), live)]);
    expect(sent.last['draw'], [
      {'id': 1, 'slow': false},
    ]);
    expect(surface(tester, 1).isHole, isTrue);
    await picture(tester, 1, serial: 0); // taken before it was asked for
    expect(surface(tester, 1).isHole, isTrue);
    await picture(tester, 1, serial: 1);
    expect(surface(tester, 1).isHole, isFalse);

    // The client keeps the pointer where nothing covers it.
    Object? open() => ((sent.last['windows']! as List).single as Map)['open'];
    expect(open(), [10, 20, 200, 70]);
    above = [const Rect.fromLTWH(110, 0, 500, 500)];
    rank[1] = 1; // anything that makes a frame
    pointer = true;
    tester.binding.scheduleFrame();
    await tester.pump();
    expect(open(), [10, 20, 100, 70]);
    pointer = false;
    tester.binding.scheduleFrame();
    await tester.pump();
    expect(open(), isEmpty);

    glass = [];
    tester.binding.scheduleFrame();
    await tester.pump();
    await tester.pump();
    expect(surface(tester, 1).isHole, isTrue);
    expect(sent.last['draw'], isEmpty);
    expect(pictures.of(1).image, isNull, reason: 'not kept when nobody paints it');
  });

  testWidgets('glass of a window below does not count', (tester) async {
    setUpLayout(tester);
    rank = {1: 1, 7: 0};
    glass = [(rect: const Rect.fromLTWH(0, 0, 300, 300), windowId: 7)];
    await show(tester, [client(1, const Rect.fromLTWH(10, 20, 200, 100), live)]);
    expect(sent.last['draw'], isEmpty);
    rank = {1: 0, 7: 1};
    tester.binding.scheduleFrame();
    await tester.pump();
    expect(sent.last['draw'], isNotEmpty);
  });

  testWidgets('behind the round corners of another client the lower one is painted', (tester) async {
    setUpLayout(tester);
    await show(tester, [
      client(1, const Rect.fromLTWH(0, 0, 200, 100), live),
      client(2, const Rect.fromLTWH(100, 50, 200, 100), live),
    ]);
    expect(sent.last['draw'], [
      {'id': 1, 'slow': true},
    ]);
    await picture(tester, 1, serial: 1);
    expect(surface(tester, 1).isHole, isTrue);
    expect(
      surface(tester, 1),
      paints
        ..rect()
        ..clipRect(rect: const Rect.fromLTWH(100, 50, 17, 17))
        ..drawImageRect(source: const Rect.fromLTWH(0, 0, 200, 100), destination: const Rect.fromLTWH(0, 0, 200, 100)),
    );
    expect(surface(tester, 2), isNot(paints..drawImageRect()));
  });

  testWidgets('an animation waits for the present content', (tester) async {
    setUpLayout(tester);
    await show(tester, [client(1, const Rect.fromLTWH(0, 0, 200, 100), live)]);
    final before = sent.last['serial']! as int;
    var ready = false;
    unawaited(layout.prepare([1]).then((_) => ready = true));
    expect(sent.last['draw'], [
      {'id': 1, 'slow': false, 'hold': true},
    ]);
    await picture(tester, 1, serial: before);
    expect(ready, isFalse, reason: 'older than the request');
    await picture(tester, 1, serial: before + 1);
    expect(ready, isTrue);
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(sent.last['draw'], isEmpty, reason: 'nothing came of it');
  });

  testWidgets('an animation does not wait for ever', (tester) async {
    setUpLayout(tester);
    await show(tester, [client(1, const Rect.fromLTWH(0, 0, 200, 100), live)]);
    var ready = false;
    unawaited(layout.prepare([1]).then((_) => ready = true));
    await tester.pump(const Duration(milliseconds: 300));
    expect(ready, isTrue);
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('the last picture stays until the window is gone', (tester) async {
    setUpLayout(tester);
    await show(tester, [client(1, const Rect.fromLTWH(0, 0, 200, 100), moving)]);
    await picture(tester, 1, serial: 1);
    expect(layout.clientUnmapped(1), isTrue);
    await tester.pump();
    expect(surface(tester, 1), paints..rect()..drawImageRect());
    await show(tester, []);
    expect(pictures.of(1).image, isNull);
    expect(layout.clientUnmapped(2), isFalse);
  });

  testWidgets('a broken message is ignored', (tester) async {
    setUpLayout(tester);
    for (final m in [ByteData(3), ByteData(32), ByteData(40)..setUint32(8, 100, Endian.host)..setUint32(12, 100, Endian.host)]) {
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(ClientPictures.channel, m, null);
    }
    expect(tester.takeException(), isNull);
  });

  List<TextureLayer> textures(WidgetTester tester) => tester.layers.whereType<TextureLayer>().toList();

  testWidgets('with a GPU a window in motion is the texture of its client', (tester) async {
    setUpLayout(tester);
    await show(tester, [client(7, const Rect.fromLTWH(10, 20, 200, 100), moving)]);
    expect(textures(tester), isEmpty);
    await texture(tester, 7, serial: sent.last['serial']! as int);
    final t = textures(tester).single;
    expect(t.textureId, 7);
    expect(t.rect.size, const Size(200, 100));
    expect(pictures.of(7).image, isNull);
  });

  testWidgets('the texture of a window under glass keeps its own size', (tester) async {
    setUpLayout(tester);
    glass = [(rect: const Rect.fromLTWH(0, 80, 400, 60), windowId: null)];
    await show(tester, [client(1, const Rect.fromLTWH(10, 20, 200, 100), live)]);
    await texture(tester, 1, serial: sent.last['serial']! as int, w: 180, h: 90);
    expect(surface(tester, 1).isHole, isFalse);
    expect(textures(tester).single.rect.size, const Size(180, 90));
    glass = [];
    surface(tester, 1).markNeedsPaint();
    await tester.pump();
    await tester.pump();
    expect(textures(tester), isEmpty);
    expect(pictures.of(1).isEmpty, isTrue);
  });

  testWidgets('a closed window gives its texture back when it has faded out', (tester) async {
    setUpLayout(tester);
    layout.clientMapped(1);
    await show(tester, [client(1, const Rect.fromLTWH(10, 20, 200, 100), moving)]);
    await texture(tester, 1, serial: 0);
    expect(layout.clientUnmapped(1), isTrue);
    await tester.pump();
    expect(textures(tester), hasLength(1));
    expect(removed, isEmpty);
    await show(tester, []);
    expect(removed, [1]);
  });
}
