import 'package:flutter/widgets.dart';

import '../applet.dart';
import '../glyphs.dart';
import '../panel.dart';
import '../services/brightness.dart';
import 'sound.dart';

/// How large everything on the screen is drawn; the compositor does it.
class DisplayScale {
  const DisplayScale({required this.read, required this.write});

  final double Function() read;
  final void Function(double) write;

  static const choices = [1.0, 1.25, 1.5, 1.75, 2.0];
}

/// The screen: its backlight, and its scale where there is a compositor.
class BrightnessApplet extends AppletBase {
  BrightnessApplet(this.brightness, {this.scale}) : super([brightness]);

  final BrightnessService brightness;
  final DisplayScale? scale;

  @override
  void onAttached() {
    final v = pref<double>('scale', 0);
    if (DisplayScale.choices.contains(v)) scale?.write(v);
  }

  void setScale(double v) {
    scale?.write(v);
    setPref('scale', v);
  }

  @override
  String get id => 'brightness';
  @override
  String get name => 'Display';
  @override
  bool get available => brightness.available || scale != null;
  @override
  String? get unavailableReason => 'This screen has no backlight that can be set.';
  @override
  bool get hasTile => brightness.available;
  @override
  bool get wideTile => true;

  void setLevel(double v) => run(() => brightness.setLevel(v));

  void step(int by, {bool showLevel = true}) {
    if (!brightness.available) return;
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
  Widget buildContent(BuildContext context, VoidCallback close) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (brightness.available) _slider(),
        if (scale case final s?) ...[
          const PanelSection('Scale'),
          for (final v in DisplayScale.choices)
            PanelRow(title: '${(v * 100).round()}%', checked: (s.read() - v).abs() < 0.01, onTap: () => setScale(v)),
        ],
      ]);
}
