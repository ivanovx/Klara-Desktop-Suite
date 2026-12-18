import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import 'app_entry.dart';

enum AppRunState { launching, running }

/// A top-level window (an `xdg_toplevel` once the Wayland backend exists).
///
/// The shell UI never animates by itself deciding state: it diffs the
/// previous and current [ShellWindow] and animates the transition
/// (appear, close, minimize ↔ restore, zoom, fullscreen). So a backend only
/// has to report state; no separate animation events are needed.
@immutable
class ShellWindow {
  const ShellWindow({
    required this.id,
    required this.appId,
    required this.title,
    required this.rect,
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
  final bool minimized;

  /// Filling the work area (green button with ⌥ / double-click title).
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
        minimized: minimized ?? this.minimized,
        zoomed: zoomed ?? this.zoomed,
        fullscreen: fullscreen ?? this.fullscreen,
        restoreRect: clearRestoreRect ? null : (restoreRect ?? this.restoreRect),
      );
}

/// The contract between the shell UI (Dock, Pane, Sora) and whatever runs
/// the apps: [SimulatedShell] today, the Klara Wayland compositor later.
abstract class ShellController extends ChangeNotifier {
  /// Every installed app.
  List<AppEntry> get catalog;

  /// App ids kept in the Dock, in Dock order.
  List<String> get pinnedAppIds;

  /// Running apps in launch order.
  Map<String, AppRunState> get runningApps;

  /// Windows in stacking order: first is bottom, last is top.
  List<ShellWindow> get windows;

  /// The app whose menus the Pane shows. Never null: falls back to Finder.
  String get focusedAppId;

  /// App currently shown in Exposé, if any.
  String? get exposedAppId;

  AppEntry? appById(String id) {
    for (final app in catalog) {
      if (app.id == id) return app;
    }
    return null;
  }

  AppEntry get focusedApp => appById(focusedAppId)!;

  bool isPinned(String appId) => pinnedAppIds.contains(appId);

  void launch(String appId);
  void activate(String appId);
  void quit(String appId);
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

  /// Topmost visible fullscreen window, if any.
  ShellWindow? get fullscreenWindow {
    for (final w in windows.reversed) {
      if (w.minimized) continue;
      return w.fullscreen ? w : null;
    }
    return null;
  }

  void setPinned(String appId, bool pinned);

  /// Move a pinned app to [toIndex] within [pinnedAppIds] (Dock drag reorder).
  void movePinned(String appId, int toIndex);
  void performMenuAction(String appId, String actionId);
  void requestExpose(String appId);
  void dismissExpose();

  /// What clicking an app icon in the Dock does:
  /// not running → launch (bounce); running in background → activate;
  /// already focused → restore a minimized window, else Exposé.
  void dockActivate(String appId) {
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
