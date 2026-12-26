import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import 'app_entry.dart';

enum AppRunState { launching, running }

/// A top-level window (an `xdg_toplevel` once the Wayland backend exists).
///
/// The shell UI never animates by itself deciding state: it diffs the
/// previous and current [ShellWindow] and animates the transition
/// (appear, close, minimize ↔ restore, zoom, fullscreen, space change).
/// So a backend only has to report state; no separate animation events.
@immutable
class ShellWindow {
  const ShellWindow({
    required this.id,
    required this.appId,
    required this.title,
    required this.rect,
    this.space = 0,
    this.minimized = false,
    this.zoomed = false,
    this.fullscreen = false,
    this.restoreRect,
  });

  final int id;
  final String appId;
  final String title;

  /// Last *committed* geometry, in desktop coordinates.
  final Rect rect;

  /// Index of the Space (virtual desktop) the window lives on.
  final int space;
  final bool minimized;

  /// Filling the work area (⌥ + green button / double-click title).
  final bool zoomed;

  /// Covering the whole screen; Pane and Dock hide.
  final bool fullscreen;

  /// Geometry to go back to when leaving zoom or fullscreen.
  final Rect? restoreRect;

  /// Geometry change that the UI should animate (vs. follow a drag 1:1).
  bool modeDiffers(ShellWindow other) => zoomed != other.zoomed || fullscreen != other.fullscreen;

  ShellWindow copyWith({
    String? title,
    Rect? rect,
    int? space,
    bool? minimized,
    bool? zoomed,
    bool? fullscreen,
    Rect? restoreRect,
    bool clearRestoreRect = false,
  }) =>
      ShellWindow(
        id: id,
        appId: appId,
        title: title ?? this.title,
        rect: rect ?? this.rect,
        space: space ?? this.space,
        minimized: minimized ?? this.minimized,
        zoomed: zoomed ?? this.zoomed,
        fullscreen: fullscreen ?? this.fullscreen,
        restoreRect: clearRestoreRect ? null : (restoreRect ?? this.restoreRect),
      );
}

/// How small and how large a window may get, its title bar included.
class SizeLimits {
  const SizeLimits({this.min = const Size(380, 260), this.max = Size.infinite});

  final Size min;
  final Size max;

  /// A window that cannot be resized: no grips, no zoom.
  bool get fixed => max.width <= min.width && max.height <= min.height;

  /// [r] with the edge or corner [side] dragged by [d]. The opposite edge
  /// stays where it is and the top not above [top].
  Rect resize(Rect r, Alignment side, Offset d, {double top = double.negativeInfinity}) {
    double fit(double v, double lo, double hi) => math.max(lo, math.min(hi, v));
    var Rect(left: l, top: t, right: rr, bottom: b) = r;
    if (side.x < 0) l = rr - fit(r.width - d.dx, min.width, max.width);
    if (side.x > 0) rr = l + fit(r.width + d.dx, min.width, max.width);
    if (side.y < 0) t = b - fit(r.height - d.dy, min.height, math.min(max.height, b - top));
    if (side.y > 0) b = t + fit(r.height + d.dy, min.height, max.height);
    return Rect.fromLTRB(l, t, rr, b);
  }
}

/// Handles menu actions for an app that runs inside the shell process
/// (Finder today). Returns true when it handled the action.
typedef InProcessMenuHandler = bool Function(String actionId);

/// Asked before windows of an app drawn by the shell close. Return true to
/// keep them for now (the app asks the user and closes them itself).
typedef CloseGuard = bool Function(List<int> windowIds);

/// The contract between the shell UI (Dock, Pane, Sora) and whatever runs
/// the apps: [SimulatedShell] today, the Klara Wayland compositor later.
abstract class ShellController extends ChangeNotifier {
  /// Every installed app.
  List<AppEntry> get catalog;

  /// App ids kept in the Dock, in Dock order.
  List<String> get pinnedAppIds;

  /// Running apps in launch order.
  Map<String, AppRunState> get runningApps;

  /// Apps that ask for attention without having been used just now; their
  /// Dock icon bounces.
  Set<String> get attentionApps => const {};

  /// Windows of all Spaces in stacking order: first is bottom, last is top.
  List<ShellWindow> get windows;

  /// The app whose menus the Pane shows. Never null: falls back to Finder.
  String get focusedAppId;

  // ── Spaces ───────────────────────────────────────────────────────────────

  int get spaceCount;
  int get currentSpace;

  /// Show Space [index]; its windows slide in, focus follows.
  void switchSpace(int index);
  void addSpace();

  /// Remove a Space; its windows move to the neighbouring one.
  void removeSpace(int index);
  void moveWindowToSpace(int windowId, int space);

  /// Windows of the current Space, bottom to top.
  List<ShellWindow> get spaceWindows => [
        for (final w in windows)
          if (w.space == currentSpace) w,
      ];

  // ── Exposé / Mission Control ─────────────────────────────────────────────

  /// Whether windows are currently spread out.
  bool get exposeActive;

  /// App whose windows are spread out; null while [exposeActive] means
  /// Mission Control (all windows of the current Space + Spaces bar).
  String? get exposedAppId;

  /// [appId] null = Mission Control.
  void requestExpose(String? appId);
  void dismissExpose();

  // ── Launchpad and modal shell UI ─────────────────────────────────────────

  bool _launchpad = false;
  bool get launchpadOpen => _launchpad;

  void setLaunchpad(bool open) {
    if (open == _launchpad) return;
    _launchpad = open;
    if (open && exposeActive) dismissExpose();
    notifyListeners();
  }

  final Set<Object> _modal = {};

  /// A dialog (or the lock screen) of [owner] is up or gone.
  void setModal(Object owner, bool modal) {
    if (modal ? _modal.add(owner) : _modal.remove(owner)) notifyListeners();
  }

  /// The shell's own UI needs the keyboard, whatever window is on top.
  bool get shellTakesKeyboard => exposeActive || _launchpad || _modal.isNotEmpty;

  // ── apps & windows ───────────────────────────────────────────────────────

  AppEntry? appById(String id) {
    for (final app in catalog) {
      if (app.id == id) return app;
    }
    return null;
  }

  AppEntry get focusedApp => appById(focusedAppId)!;

  bool isPinned(String appId) => pinnedAppIds.contains(appId);

  ShellWindow? windowById(int id) {
    for (final w in windows) {
      if (w.id == id) return w;
    }
    return null;
  }

  /// Topmost visible window of [appId] on the current Space.
  ShellWindow? topWindowOf(String appId) {
    for (final w in windows.reversed) {
      if (w.appId == appId && !w.minimized && w.space == currentSpace) return w;
    }
    return null;
  }

  /// The window the keyboard belongs to: the one last chosen of the focused
  /// app. Mostly the topmost; a dialog stays above the window it belongs to.
  ShellWindow? get focusedWindow => topWindowOf(focusedAppId);

  /// The program draws the title bar of this window itself (GTK header bars,
  /// browsers); the shell only adds corners, shadow and resize grips.
  bool hasOwnTitleBar(int windowId) => false;

  SizeLimits sizeLimits(int windowId) => const SizeLimits();

  /// The window a dialog belongs to; the dialog stays above it.
  int? parentOf(int windowId) => null;

  void launch(String appId);
  void activate(String appId);
  void quit(String appId);

  /// Open a new window for [appId] (in-process apps such as Finder use this
  /// to create windows) and return its id.
  int openWindow(String appId, {String? title, Rect? rect});
  void setWindowTitle(int windowId, String title);

  /// Clicking the empty desktop: Finder becomes the focused app without
  /// raising any window.
  void focusDesktop();

  void focusWindow(int windowId);
  void minimizeWindow(int windowId);
  void restoreWindow(int windowId);
  void closeWindow(int windowId);
  void moveWindow(int windowId, Offset delta);

  /// Ask for a new geometry (interactive resize). On Wayland this sends
  /// `xdg_toplevel.configure`; [windows] only changes once the client has
  /// committed a buffer of the new size, so the UI never shows a stretched
  /// or black frame.
  void resizeWindow(int windowId, Rect rect);

  /// Toggle filling the [workArea]. Leaving restores the previous rect.
  void toggleZoom(int windowId);

  /// Toggle covering the whole screen. Leaving restores the previous rect.
  void toggleFullscreen(int windowId);

  /// Screen size and the area left free by Pane and Dock; reported by the
  /// shell UI whenever its layout changes. Used for zoom and fullscreen.
  void setScreen(Size screen, Rect workArea);
  Size get screenSize;
  Rect get workArea;

  /// Topmost visible window of the current Space if it is fullscreen.
  ShellWindow? get fullscreenWindow {
    for (final w in windows.reversed) {
      if (w.minimized || w.space != currentSpace) continue;
      return w.fullscreen ? w : null;
    }
    return null;
  }

  void setPinned(String appId, bool pinned);

  /// Move a pinned app to [toIndex] within [pinnedAppIds] (Dock drag reorder).
  void movePinned(String appId, int toIndex);
  void performMenuAction(String appId, String actionId);

  // ── in-process apps ──────────────────────────────────────────────────────

  final Map<String, InProcessMenuHandler> _inProcess = {};

  /// Apps drawn by the shell itself (Finder) handle their own menu actions.
  void registerMenuHandler(String appId, InProcessMenuHandler handler) => _inProcess[appId] = handler;
  void unregisterMenuHandler(String appId) => _inProcess.remove(appId);

  final Map<String, CloseGuard> _closeGuards = {};

  void registerCloseGuard(String appId, CloseGuard guard) => _closeGuards[appId] = guard;
  void unregisterCloseGuard(String appId) => _closeGuards.remove(appId);

  /// Backends call this before closing windows of [appId] on request.
  @protected
  bool closeHeldBack(String appId, List<int> windowIds) =>
      windowIds.isNotEmpty && (_closeGuards[appId]?.call(windowIds) ?? false);

  /// Backends call this first from [performMenuAction].
  @protected
  bool dispatchToInProcessApp(String appId, String actionId) => _inProcess[appId]?.call(actionId) ?? false;

  /// What clicking an app icon in the Dock does:
  /// not running → launch (bounce); running in background → activate;
  /// already focused → restore a minimized window, else App Exposé.
  void dockActivate(String appId) {
    if (appId == launcherAppId) {
      setLaunchpad(!_launchpad);
      return;
    }
    if (_launchpad) {
      // Choosing an app closes Launchpad and shows the app.
      setLaunchpad(false);
      activate(appId);
      return;
    }
    final state = runningApps[appId];
    if (state == null) {
      launch(appId);
    } else if (state == AppRunState.launching) {
      return;
    } else if (focusedAppId != appId) {
      activate(appId);
    } else {
      final minimized = windows.where((w) => w.appId == appId && w.minimized);
      if (minimized.isNotEmpty) {
        restoreWindow(minimized.last.id);
      } else {
        requestExpose(appId);
      }
    }
  }
}
