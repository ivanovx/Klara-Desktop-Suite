import 'package:flutter/widgets.dart';

import '../applet.dart';
import '../panel.dart';
import '../services/keyboard.dart';

/// Which language the keys type.
class KeyboardApplet extends AppletBase {
  KeyboardApplet(this.keyboard) : super([keyboard]);

  final KeyboardService keyboard;

  @override
  String get id => 'keyboard';
  @override
  String get name => 'Input Sources';
  @override
  bool get active => keyboard.sources.length > 1;
  @override
  String? get settingsPage => 'keyboard';

  @override
  void onScroll(double steps) => keyboard.next();

  @override
  Widget buildIcon(BuildContext context, AppletStyle style) => Container(
        height: 16,
        padding: const EdgeInsets.symmetric(horizontal: 4),
        alignment: Alignment.center,
        decoration: BoxDecoration(border: Border.all(color: style.color, width: 1.2), borderRadius: BorderRadius.circular(4)),
        child: Text(keyboard.badge(keyboard.activeIndex), style: style.text.copyWith(fontSize: 10, height: 1.1, fontWeight: FontWeight.w700, shadows: const [])),
      );

  @override
  Widget buildContent(BuildContext context, VoidCallback close) {
    final c = PanelColors.of(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (final (i, s) in keyboard.sources.indexed)
        PanelRow(
          title: s.label,
          checked: i == keyboard.activeIndex,
          trailing: Text(keyboard.badge(i), style: c.style(size: 11, weight: FontWeight.w700, color: c.muted)),
          onTap: () {
            keyboard.use(i);
            close();
          },
        ),
      if (keyboard.sources.length > 1 && keyboard.switchKey != SwitchKey.none) PanelNote('Switch with ${keyboard.switchKey.label}'),
    ]);
  }
}
