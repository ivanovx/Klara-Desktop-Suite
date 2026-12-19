import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:klara_ui/klara_ui.dart';

import 'glyphs.dart';
import 'host.dart';
import 'panel.dart';

/// The volume or brightness just set with a key, for a moment.
class AppletHud extends StatefulWidget {
  const AppletHud({super.key, required this.host});

  final AppletHost host;

  @override
  State<AppletHud> createState() => _AppletHudState();
}

class _AppletHudState extends State<AppletHud> {
  AppletGlyph? _glyph;
  double _level = 0;
  Timer? _hide;

  @override
  void initState() {
    super.initState();
    widget.host.onLevel = (glyph, level) {
      _hide?.cancel();
      _hide = Timer(const Duration(milliseconds: 1400), () => setState(() => _glyph = null));
      setState(() {
        _glyph = glyph as AppletGlyph;
        _level = level;
      });
    };
  }

  @override
  void dispose() {
    _hide?.cancel();
    widget.host.onLevel = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final g = _glyph;
    if (g == null) return const SizedBox.shrink();
    final c = PanelColors.of(context);
    return IgnorePointer(
      child: GlassSurface(
        borderRadius: BorderRadius.circular(16),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          GlyphIcon(g, color: c.text, level: _level, size: 20),
          const SizedBox(width: 12),
          ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: SizedBox(
              width: 160,
              height: 6,
              child: ColoredBox(color: c.fill, child: FractionallySizedBox(alignment: Alignment.centerLeft, widthFactor: _level, child: ColoredBox(color: c.text))),
            ),
          ),
        ]),
      ),
    );
  }
}
