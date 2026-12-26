import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:klara_applets/klara_applets.dart';
import 'package:klara_core/klara_core.dart';
import 'package:klara_dock/klara_dock.dart';
import 'package:klara_finder/klara_finder.dart';
import 'package:klara_freedesktop/klara_freedesktop.dart';
import 'package:klara_pane/klara_pane.dart';
import 'package:klara_pod/klara_pod.dart';
import 'package:klara_skal/klara_skal.dart';
import 'package:klara_ui/klara_ui.dart';
import 'package:klara_wayland/klara_wayland.dart';

import 'launchpad.dart';
import 'session/session_controller.dart';
import 'session/settings_view.dart';
import 'sim_window.dart';
import 'spaces_bar.dart';
import 'wallpaper.dart';
import 'wallpapers.dart';
import 'window_layer.dart';

/// The whole desktop as one Flutter tree, bottom to top:
/// wallpaper → desktop icons → (widgets, later) → windows (with Spaces and
/// Exposé) → Quick Look → Launchpad → Finder dialogs → Spaces bar → Pane → Dock.
///
/// When the top window is fullscreen, Pane and Dock slide away and come
/// back while the pointer touches the top / bottom screen edge.
class Desktop extends StatefulWidget {
  const Desktop({super.key, required this.shell, required this.finder, required this.pods, required this.session, required this.skal, required this.applets, required this.freedesktop, required this.onSystemAction});

  final ShellController shell;
  final FinderService finder;
  final PodService pods;
  final SessionController session;
  final SkalService skal;
  final KlaraApplets applets;
  final FreedesktopServices freedesktop;
  final ValueChanged<String> onSystemAction;

  @override
  State<Desktop> createState() => _DesktopState();
}

class _DesktopState extends State<Desktop> {
  final ShellAnchors _anchors = ShellAnchors();
  bool _revealPane = false;
  bool _revealDock = false;

  @override
  void initState() {
    super.initState();
    if (widget.shell case final WaylandShell s) s.layout.glass = GlassArea.onScreen;
  }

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
    settingsAppId: (context, window, focused) => SettingsView(controller: widget.session, applets: widget.applets, window: window, focused: focused),
    skalAppId: (context, window, focused) => SkalView(service: widget.skal, window: window, focused: focused),
  };

  /// The fullscreen window has its title bar from the shell.
  bool get _shellTitle {
    final w = widget.shell.fullscreenWindow, shell = widget.shell;
    return w != null && shell is WaylandShell && shell.isClientWindow(w.id) && !shell.hasOwnTitleBar(w.id);
  }

  /// On Klara: where a Wayland client shows.
  Widget? _clientBody(ShellWindow window, ValueListenable<bool> live) {
    final shell = widget.shell;
    if (shell is! WaylandShell) return null;
    final id = shell.clientIdOf(window.id);
    if (id == null) return null;
    return ClientDragArea(
      shell: shell,
      windowId: window.id,
      child: ClientSurface(clientId: id, layout: shell.layout, live: live, rounded: !window.fullscreen),
    );
  }

  Future<void>? _prepareContent(Iterable<int> windowIds) {
    final shell = widget.shell;
    return shell is WaylandShell ? shell.prepareContent(windowIds) : null;
  }

  static EdgeInsets _exposeInsets(bool missionControl) => EdgeInsets.fromLTRB(
        56,
        KlaraTokens.paneHeight + (missionControl ? SpacesBar.thumbHeight + 64 : 36),
        56,
        Dock.reservedHeight(const DockMetrics()) + 40,
      );

  Place _folderPlace(DockFolder f) => switch (f.id) {
        'downloads' => Place.downloads,
        'documents' => Place.documents,
        _ => Place.home,
      };

  String _folderPath(DockFolder f) => widget.finder.files.pathOf(_folderPlace(f));

  void _openFolder(DockFolder f) => widget.finder.openPlace(_folderPlace(f));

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
            final launchpad = shell.launchpadOpen;
            final showPane = !launchpad && (!fullscreen || _revealPane);
            final showDock = launchpad || !fullscreen || _revealDock;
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
                    prepareContent: _prepareContent,
                    revealTitle: _revealPane,
                  ),
                ),
                Positioned.fill(child: QuickLookOverlay(service: finder)),
                Positioned.fill(
                  child: Launchpad(
                    shell: shell,
                    pods: widget.pods,
                    onUninstall: finder.uninstallApp,
                    onShowInFinder: finder.reveal,
                    bottomInset: Dock.reservedHeight(const DockMetrics()),
                  ),
                ),
                Positioned.fill(child: FinderPanels(service: finder)),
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
                      child: SpacesBar(shell: shell),
                    ),
                  ),
                ),

                // Edge triggers while fullscreen.
                if (fullscreen) ...[
                  Positioned.fill(
                    child: MouseRegion(
                      opaque: false,
                      onHover: (e) {
                        // Both bars stay while the pointer is on either.
                        final y = e.localPosition.dy;
                        final show = y < 3 || (_revealPane && y < KlaraTokens.paneHeight + (_shellTitle ? kClientTitleBarHeight : 0));
                        if (show != _revealPane) setState(() => _revealPane = show);
                      },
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
                    child: Pane(
                      controller: shell,
                      // Over a fullscreen window the bar needs its own backdrop.
                      backdropBrightness: fullscreen ? Brightness.light : WallpaperScope.of(context)?.topBrightness ?? Brightness.dark,
                      solid: fullscreen,
                      applets: widget.applets.host,
                      onSystemAction: widget.onSystemAction,
                    ),
                  ),
                ),
                Positioned(
                  top: KlaraTokens.paneHeight + 14,
                  right: 14,
                  child: Column(crossAxisAlignment: CrossAxisAlignment.end, spacing: 10, children: [
                    AppletHud(host: widget.applets.host),
                    NotificationBanners(service: widget.freedesktop.notifications, iconOf: widget.freedesktop.notificationsApplet.iconOf),
                  ]),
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
                      child: ValueListenableBuilder<bool>(
                        valueListenable: finder.trashFull,
                        builder: (context, trashFull, _) => Dock(
                          controller: shell,
                          onOpenFolder: _openFolder,
                          onOpenTrash: () => finder.openPlace(Place.trash),
                          onShowAppInFinder: (_) => finder.openPlace(Place.applications),
                          trashFull: trashFull,
                          onDropToTrash: (paths) => finder.drop(paths, finder.pathOf(Place.trash)),
                          onDropToFolder: (f, paths) => finder.drop(paths, _folderPath(f)),
                          onEmptyTrash: finder.emptyTrash,
                        ),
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
