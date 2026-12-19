import 'package:flutter/widgets.dart';

import '../applet.dart';
import '../glyphs.dart';
import '../panel.dart';
import '../services/power.dart';

class BatteryApplet extends AppletBase {
  BatteryApplet(this.power) : super([power]);

  final PowerService power;

  @override
  String get id => 'battery';
  @override
  String get name => 'Battery';
  @override
  bool get available => power.hasBattery;
  @override
  String? get unavailableReason => 'This computer has no battery.';
  @override
  bool get active => !power.full;
  @override
  bool get hasTile => true;

  bool get showPercent => pref('percent', false);
  set showPercent(bool v) => setPref('percent', v);

  AppletGlyph get glyph => power.charging || power.pluggedIn ? AppletGlyph.charging : AppletGlyph.battery;
  String get percent => '${(power.level * 100).round()}%';

  String get status {
    if (power.full) return 'Charged';
    final l = power.left;
    final time = l == null ? '' : (l.inHours > 0 ? '${l.inHours} h ${l.inMinutes % 60} min' : '${l.inMinutes} min');
    if (power.charging) return time.isEmpty ? 'Charging' : '$time until full';
    if (power.pluggedIn) return 'Not charging';
    return time.isEmpty ? 'On battery' : '$time left';
  }

  static String profileName(String p) => switch (p) { 'power-saver' => 'Low Power', 'balanced' => 'Automatic', 'performance' => 'High Power', _ => p };

  @override
  Widget buildIcon(BuildContext context, AppletStyle style) => Row(mainAxisSize: MainAxisSize.min, children: [
        if (showPercent) Padding(padding: const EdgeInsets.only(right: 5), child: Text(percent, style: style.text.copyWith(fontSize: 12))),
        GlyphIcon(glyph, color: style.color, level: power.level, size: 13),
      ]);

  @override
  Widget buildTile(BuildContext context, VoidCallback open) => PanelTile(glyph: glyph, on: false, level: power.level, title: '$name $percent', subtitle: status, onOpen: open);

  @override
  Widget buildContent(BuildContext context, VoidCallback close) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        PanelRow(title: percent, subtitle: status),
        PanelRow(title: 'Power source', trailing: Text(power.pluggedIn ? 'Power adapter' : 'Battery', style: PanelColors.of(context).style(color: PanelColors.of(context).muted))),
        if (power.profiles.isNotEmpty) ...[
          const PanelSection('Energy Mode'),
          for (final p in power.profiles) PanelRow(title: profileName(p), checked: p == power.profile, onTap: () => run(() => power.setProfile(p))),
        ],
        const PanelDivider(),
        PanelRow(title: 'Show Percentage', checked: showPercent, onTap: () => showPercent = !showPercent),
      ]);
}
