import 'package:flutter/widgets.dart';
import 'package:klara_ui/klara_ui.dart';

import '../wallpaper.dart';
import '../wallpapers.dart';

/// System Settings → Wallpaper.
class WallpaperPage extends StatelessWidget {
  const WallpaperPage({super.key});

  @override
  Widget build(BuildContext context) {
    final w = WallpaperScope.of(context);
    if (w == null) return const SizedBox.shrink();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SettingsTitle('Wallpaper'),
      Wrap(spacing: 14, runSpacing: 14, children: [
        for (final c in w.choices)
          Semantics(
            button: true,
            selected: c.id == w.current.id,
            label: c.name,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => w.choose(c),
              child: SizedBox(
                width: 152,
                child: Column(children: [
                  Container(
                    height: 97,
                    padding: const EdgeInsets.all(3),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(11),
                      border: Border.all(color: c.id == w.current.id ? KlaraTokens.accent : const Color(0x00000000), width: 3),
                    ),
                    child: ClipRRect(borderRadius: BorderRadius.circular(6), child: SizedBox.expand(child: WallpaperView(c))),
                  ),
                  const SizedBox(height: 4),
                  ExcludeSemantics(child: Text(c.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: uiText(size: 12))),
                ]),
              ),
            ),
          ),
      ]),
      const SizedBox(height: 16),
      if (w.choices.length > 1) const SettingsNote('Photos from Unsplash carry the name of their photographer.') else const SettingsNote('No other wallpapers are installed.'),
    ]);
  }
}
