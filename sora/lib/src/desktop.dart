import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:klara_core/klara_core.dart';
import 'package:klara_dock/klara_dock.dart';
import 'package:klara_finder/klara_finder.dart';
import 'package:klara_pane/klara_pane.dart';
import 'package:klara_ui/klara_ui.dart';
import 'package:klara_wayland/klara_wayland.dart';

import 'sim_window.dart';
import 'spaces_bar.dart';
import 'wallpaper.dart';
import 'window_layer.dart';

/// The whole desktop as one Flutter tree, bottom to top:
/// wallpaper → desktop icons → (widgets, later) → windows (with Spaces and
/// Exposé) → Quick Look → Spaces bar → Pane → Dock.
///
/// When the top window is fullscreen, Pane and Dock slide away and come
/// back while the pointer touches the top / bottom screen edge.
class Desktop extends StatefulWidget {
  const Desktop({super.key, required this.shell, required this.finder, required this.onSystemAction});

  final ShellController shell;
  final FinderService finder;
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

  late final Map<String, WindowContentBuilder> _contents = {
    finderAppId: (context, window, focused) => FinderView(service: widget.finder, window: window, focused: focused),
  };

  /// On Klara: the hole through which a Wayland client shows.
  Widget? _clientBody(ShellWindow window, ValueListenable<bool> live) {
    final shell = widget.shell;
    if (shell is! WaylandShell) return null;
    final id = shell.clientIdOf(window.id);
    if (id == null) return null;
    return ClientSurface(clientId: id, layout: shell.layout, live: live, picture: shell.pictures.of(id));
  }

  /// Last picture of a Wayland client, for Dock and Spaces thumbnails.
  Widget? _windowPicture(ShellWindow window) {
    final shell = widget.shell;
    if (shell is! WaylandShell) return null;
    final id = shell.clientIdOf(window.id);
    return id == null ? null : ClientPicture(picture: shell.pictures.of(id));
  }

  /// The Pane's status items, plus what only the compositor can offer.
  List<PaneStatusItem>? _statusItems() {
    final shell = widget.shell;
    if (shell is! WaylandShell) return null;
    final layouts = shell.keyboardLayouts;
    return [
      if (layouts.length > 1)
        PaneStatusItem(
          id: 'keyboard',
          builder: (c) => Text(
            layouts[shell.activeKeyboardLayout].short.toUpperCase(),
            style: KlaraTokens.text.copyWith(color: c, fontSize: 12.5, fontWeight: FontWeight.w600),
          ),
          menu: [
            for (var i = 0; i < layouts.length; i++)
              MenuAction('keyboard_layout:$i', layouts[i].name, checked: i == shell.activeKeyboardLayout),
          ],
        ),
      PaneStatusItem(
        id: 'display',
        builder: (c) => Text(
          '${(shell.scale * 100).round()}%',
          style: KlaraTokens.text.copyWith(color: c, fontSize: 12.5, fontWeight: FontWeight.w600),
        ),
        menu: [
          for (final s in const [1.0, 1.25, 1.5, 1.75, 2.0])
            MenuAction('display_scale:$s', '${(s * 100).round()}%', checked: s == shell.scale),
        ],
      ),
      ...Pane.defaultStatusItems,
    ];
  }

  static EdgeInsets _exposeInsets(bool missionControl) => EdgeInsets.fromLTRB(
        56,
        KlaraTokens.paneHeight + (missionControl ? SpacesBar.thumbHeight + 64 : 36),
        56,
        Dock.reservedHeight(const DockMetrics()) + 40,
      );

  void _openFolder(DockFolder f) => widget.finder.openPlace(switch (f.id) {
        'downloads' => Place.downloads,
        'documents' => Place.documents,
        _ => Place.home,
      });

  @override
  Widget build(BuildContext context) {
    final shell = widget.shell;
    final finder = widget.finder;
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
                Positioned.fill(
                  child: DesktopIcons(
                    service: finder,
                    padding: EdgeInsets.only(
                      top: KlaraTokens.paneHeight + 6,
                      bottom: Dock.reservedHeight(const DockMetrics()) + 4,
                    ),
                  ),
                ),
                Positioned.fill(
                  child: WindowLayer(
                    shell: shell,
                    contents: _contents,
                    exposeInsets: _exposeInsets,
                    clientBody: _clientBody,
                  ),
                ),
                Positioned.fill(child: QuickLookOverlay(service: finder)),
                Positioned(
                  top: KlaraTokens.paneHeight + 18,
                  left: 0,
                  right: 0,
                  child: _Slide(
                    visible: shell.exposeActive && shell.exposedAppId == null,
                    hiddenOffset: const Offset(0, -1.6),
                    child: AnimatedOpacity(
                      opacity: shell.exposeActive && shell.exposedAppId == null ? 1 : 0,
                      duration: KlaraTokens.medium,
                      child: SpacesBar(shell: shell, windowPicture: _windowPicture),
                    ),
                  ),
                ),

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
                        statusItems: _statusItems(),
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
                      child: Dock(
                        controller: shell,
                        onOpenFolder: _openFolder,
                        windowPicture: _windowPicture,
                        onOpenTrash: () => finder.openPlace(Place.trash),
                        onShowAppInFinder: (_) => finder.openPlace(Place.applications),
                      ),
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
