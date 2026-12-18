import 'package:flutter/widgets.dart';
import 'package:klara_core/klara_core.dart';
import 'package:klara_dock/klara_dock.dart';
import 'package:klara_pane/klara_pane.dart';
import 'package:klara_ui/klara_ui.dart';

import 'expose.dart';
import 'wallpaper.dart';
import 'window_layer.dart';

/// The whole desktop as one Flutter tree, bottom to top:
/// wallpaper → (widgets, later) → windows → Exposé → Pane → Dock.
///
/// When the top window is fullscreen, Pane and Dock slide away and come
/// back while the pointer touches the top / bottom screen edge.
class Desktop extends StatefulWidget {
  const Desktop({super.key, required this.shell, required this.onSystemAction});

  final ShellController shell;
  final ValueChanged<String> onSystemAction;

  @override
  State<Desktop> createState() => _DesktopState();
}

class _DesktopState extends State<Desktop> {
  final ShellAnchors _anchors = ShellAnchors();
  bool _revealPane = false;
  bool _revealDock = false;

  @override
  void dispose() {
    _anchors.dispose();
    super.dispose();
  }

  void _reportScreen(Size size) {
    final work = Rect.fromLTRB(
      0,
      KlaraTokens.paneHeight,
      size.width,
      size.height - Dock.reservedHeight(const DockMetrics()),
    );
    if (widget.shell.screenSize == size && widget.shell.workArea == work) return;
    // Not during build: the shell notifies listeners.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.shell.setScreen(size, work);
    });
  }

  @override
  Widget build(BuildContext context) {
    final shell = widget.shell;
    return ShellAnchorsScope(
      anchors: _anchors,
      child: LayoutBuilder(builder: (context, constraints) {
        _reportScreen(constraints.biggest);
        return ListenableBuilder(
          listenable: shell,
          builder: (context, _) {
            final fullscreen = shell.fullscreenWindow != null;
            final showPane = !fullscreen || _revealPane;
            final showDock = !fullscreen || _revealDock;
            return Stack(
              children: [
                const Positioned.fill(child: KlaraWallpaper()),
                Positioned.fill(child: WindowLayer(shell: shell)),
                if (shell.exposedAppId != null) Positioned.fill(child: ExposeOverlay(shell: shell)),

                // Edge triggers while fullscreen.
                if (fullscreen) ...[
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    height: 3,
                    child: MouseRegion(
                      opaque: false,
                      onEnter: (_) => setState(() => _revealPane = true),
                      child: const SizedBox.expand(),
                    ),
                  ),
                  Positioned(
                    bottom: 0,
                    left: 0,
                    right: 0,
                    height: 3,
                    child: MouseRegion(
                      opaque: false,
                      onEnter: (_) => setState(() => _revealDock = true),
                      child: const SizedBox.expand(),
                    ),
                  ),
                ],

                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: _Slide(
                    visible: showPane,
                    hiddenOffset: const Offset(0, -1.2),
                    child: MouseRegion(
                      onExit: (_) {
                        if (_revealPane) setState(() => _revealPane = false);
                      },
                      child: Pane(
                        controller: shell,
                        // Over a fullscreen window the bar needs its own backdrop.
                        backdropBrightness: fullscreen ? Brightness.light : KlaraWallpaper.topBrightness,
                        solid: fullscreen,
                        onSystemAction: widget.onSystemAction,
                      ),
                    ),
                  ),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: _Slide(
                    visible: showDock,
                    hiddenOffset: const Offset(0, 1),
                    child: MouseRegion(
                      opaque: false,
                      onExit: (_) {
                        if (_revealDock) setState(() => _revealDock = false);
                      },
                      child: Dock(controller: shell),
                    ),
                  ),
                ),
              ],
            );
          },
        );
      }),
    );
  }
}

/// Spring-like slide used for hiding Pane / Dock.
class _Slide extends StatelessWidget {
  const _Slide({required this.visible, required this.hiddenOffset, required this.child});

  final bool visible;
  final Offset hiddenOffset;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      ignoring: !visible,
      child: AnimatedSlide(
        offset: visible ? Offset.zero : hiddenOffset,
        duration: KlaraTokens.medium,
        curve: visible ? Curves.easeOutBack : Curves.easeInCubic,
        child: child,
      ),
    );
  }
}
