import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:klara_ui/klara_ui.dart';

import '../applet.dart';
import '../glyphs.dart';
import '../panel.dart';

/// Dark glass, transparency. Remembers them, too.
class AppearanceApplet extends AppletBase {
  final ValueNotifier<GlassSettingsData> _glass = ValueNotifier(const GlassSettingsData());
  ValueListenable<GlassSettingsData> get glass => _glass;

  @override
  String get id => 'appearance';
  @override
  String get name => 'Appearance';
  @override
  AppletShow get defaultShow => AppletShow.never;
  @override
  bool get active => dark;
  @override
  bool get hasTile => true;

  bool get dark => pref('dark', false);
  set dark(bool v) => setPref('dark', v);
  bool get reduceTransparency => pref('reduce_transparency', false);
  set reduceTransparency(bool v) => setPref('reduce_transparency', v);
  double get transparency => pref('transparency', 1.0).clamp(0.0, 1.0);
  set transparency(double v) => setPref('transparency', v);

  /// File name of the wallpaper; '' is the painted one.
  String get wallpaper => pref('wallpaper', '');
  set wallpaper(String v) => setPref('wallpaper', v);

  void _update() => _glass.value = GlassSettingsData(dark: dark, reduceTransparency: reduceTransparency, transparency: transparency);

  @override
  void onAttached() => _update();

  @override
  void changed() {
    _update();
    super.changed();
  }

  @override
  Widget buildIcon(BuildContext context, AppletStyle style) => GlyphIcon(AppletGlyph.appearance, color: style.color);

  @override
  Widget buildTile(BuildContext context, VoidCallback open) =>
      PanelTile(glyph: AppletGlyph.appearance, on: dark, title: name, subtitle: dark ? 'Dark' : 'Light', onToggle: () => dark = !dark, onOpen: open);

  @override
  Widget buildContent(BuildContext context, VoidCallback close) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        PanelRow(title: 'Dark Glass', trailing: KlaraSwitch(value: dark, onChanged: (v) => dark = v)),
        PanelRow(title: 'Reduce Transparency', trailing: KlaraSwitch(value: reduceTransparency, onChanged: (v) => reduceTransparency = v)),
        if (!reduceTransparency) ...[
          const PanelSection('Transparency'),
          PanelSlider(glyph: AppletGlyph.appearance, value: transparency, onChanged: (v) => transparency = v),
        ],
      ]);

  @override
  void dispose() {
    _glass.dispose();
    super.dispose();
  }
}
