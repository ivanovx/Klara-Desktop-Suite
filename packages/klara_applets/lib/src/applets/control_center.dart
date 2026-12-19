import 'package:flutter/widgets.dart';

import '../applet.dart';
import '../glyphs.dart';
import '../panel.dart';

/// The other applets' tiles in one place.
class ControlCenterApplet extends AppletBase {
  @override
  String get id => 'control_center';
  @override
  String get name => 'Control Centre';
  @override
  double get panelWidth => 320;
  @override
  String? get settingsPage => 'menubar';

  @override
  Widget buildIcon(BuildContext context, AppletStyle style) => GlyphIcon(AppletGlyph.controlCenter, color: style.color, size: 14);

  @override
  void onOpened() {
    super.onOpened();
    _follow(true);
  }

  @override
  void onClosed() {
    super.onClosed();
    _follow(false);
  }

  final Set<Applet> _followed = {};
  void _follow(bool on) {
    for (final a in _followed) {
      a.removeListener(changed);
    }
    _followed.clear();
    if (!on) return;
    for (final a in host.applets.where((a) => a.hasTile)) {
      a.addListener(changed);
      _followed.add(a);
    }
  }

  @override
  Widget buildContent(BuildContext context, VoidCallback close) {
    final tiles = host.applets.where((a) => a.available && a.inControlCenter).toList();
    final small = tiles.where((a) => !a.wideTile).toList(), wide = tiles.where((a) => a.wideTile);
    void open(Applet a) {
      close();
      host.openPanel(a.id);
    }

    Widget card(Widget child) => Container(
          margin: const EdgeInsets.all(3),
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(color: PanelColors.of(context).hover, borderRadius: BorderRadius.circular(12)),
          child: child,
        );
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (var i = 0; i < small.length; i += 2)
        Row(children: [
          Expanded(child: card(small[i].buildTile(context, () => open(small[i])))),
          if (i + 1 < small.length) Expanded(child: card(small[i + 1].buildTile(context, () => open(small[i + 1])))),
        ]),
      for (final a in wide) card(a.buildTile(context, () => open(a))),
      if (tiles.isEmpty) const PanelNote('Choose what to show here in the settings.'),
    ]);
  }

  @override
  void dispose() {
    _follow(false);
    super.dispose();
  }
}
