import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import 'app_entry.dart';

enum AppRunState { launching, running }

/// A top-level window (an `xdg_toplevel` once the Wayland backend exists).
@immutable
class ShellWindow {
  const ShellWindow({
    required this.id,
    required this.appId,
    required this.title,
    required this.rect,
    this.minimized = false,
  });

  final int id;
  final String appId;
  final String title;
  final Rect rect;
  final bool minimized;

  ShellWindow copyWith({String? title, Rect? rect, bool? minimized}) => ShellWindow(
        id: id,
        appId: appId,
        title: title ?? this.title,
        rect: rect ?? this.rect,
        minimized: minimized ?? this.minimized,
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
