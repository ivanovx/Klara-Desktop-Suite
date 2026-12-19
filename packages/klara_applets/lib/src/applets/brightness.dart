import 'package:flutter/widgets.dart';

import '../applet.dart';
import '../glyphs.dart';
import '../panel.dart';
import '../services/brightness.dart';
import 'sound.dart';

class BrightnessApplet extends AppletBase {
  BrightnessApplet(this.brightness) : super([brightness]);

  final BrightnessService brightness;

  @override
  String get id => 'brightness';
  @override
  String get name => 'Display';
  @override
  bool get available => brightness.available;
  @override
  String? get unavailableReason => 'This screen has no backlight that can be set.';
  @override
  bool get hasTile => true;
  @override
  bool get wideTile => true;

  void setLevel(double v) => run(() => brightness.setLevel(v));

  void step(int by, {bool showLevel = true}) {
    if (!available) return;
    final v = (((brightness.level * 16).round() + by) / 16).clamp(0.0, 1.0);
    if (showLevel) host.showLevel(AppletGlyph.sun, v);
    setLevel(v);
  }

  @override
  void onScroll(double steps) => step(steps > 0 ? 1 : -1, showLevel: false);

  @override
  Widget buildIcon(BuildContext context, AppletStyle style) => GlyphIcon(AppletGlyph.sun, color: style.color);

  Widget _slider() => PanelSlider(glyph: AppletGlyph.sun, value: brightness.level, onChanged: setLevel);

  @override
  Widget buildTile(BuildContext context, VoidCallback open) => TitledSlider(title: name, onOpen: open, slider: _slider());

  @override
  Widget buildContent(BuildContext context, VoidCallback close) => _slider();
}
