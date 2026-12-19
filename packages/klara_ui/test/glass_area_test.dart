import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:klara_ui/klara_ui.dart';

void main() {
  testWidgets('glass is reported while it is painted, with its window', (tester) async {
    Future<void> show({double opacity = 1, bool offstage = false}) => tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Stack(children: [
              Positioned(
                left: 30,
                top: 40,
                width: 100,
                height: 50,
                child: Opacity(
                  opacity: opacity,
                  child: Offstage(offstage: offstage, child: const GlassSurface(child: SizedBox.expand())),
                ),
              ),
              const Positioned(
                left: 0,
                top: 200,
                width: 80,
                height: 80,
                child: GlassLevel(windowId: 5, child: GlassSurface(child: SizedBox.expand())),
              ),
            ]),
          ),
        );
    const window = (rect: Rect.fromLTWH(0, 200, 80, 80), windowId: 5);
    await show();
    expect(GlassArea.onScreen(), unorderedEquals([(rect: const Rect.fromLTWH(30, 40, 100, 50), windowId: null), window]));
    await show(opacity: 0);
    expect(GlassArea.onScreen(), [window]);
    await show(offstage: true);
    expect(GlassArea.onScreen(), [window]);
    await tester.pumpWidget(const SizedBox());
    expect(GlassArea.onScreen(), isEmpty);
  });
}
