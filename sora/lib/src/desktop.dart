import 'package:flutter/widgets.dart';
import 'package:klara_core/klara_core.dart';
import 'package:klara_dock/klara_dock.dart';
import 'package:klara_pane/klara_pane.dart';

import 'expose.dart';
import 'wallpaper.dart';
import 'window_layer.dart';

/// The whole desktop as one Flutter tree, bottom to top:
/// wallpaper → (widgets, later) → windows → Exposé → Pane → Dock.
class Desktop extends StatelessWidget {
  const Desktop({super.key, required this.shell, required this.onSystemAction});

  final ShellController shell;
  final ValueChanged<String> onSystemAction;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: shell,
      builder: (context, _) => Stack(
        children: [
          const Positioned.fill(child: KlaraWallpaper()),
          Positioned.fill(child: WindowLayer(shell: shell)),
          if (shell.exposedAppId != null) Positioned.fill(child: ExposeOverlay(shell: shell)),
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: Pane(
              controller: shell,
              backdropBrightness: KlaraWallpaper.topBrightness,
              onSystemAction: onSystemAction,
            ),
          ),
          Positioned(left: 0, right: 0, bottom: 0, child: Dock(controller: shell)),
        ],
      ),
    );
  }
}
