import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:klara_applets/klara_applets.dart';
import 'package:klara_core/klara_core.dart';
import 'package:klara_finder/klara_finder.dart';
import 'package:klara_freedesktop/klara_freedesktop.dart';
import 'package:klara_pod/klara_pod.dart';
import 'package:klara_session/klara_session.dart';
import 'package:klara_skal/klara_skal.dart';
import 'package:klara_ui/klara_ui.dart';
import 'package:klara_wayland/klara_wayland.dart';

import 'src/catalog.dart';
import 'src/desktop.dart';
import 'src/dev_driver.dart';
import 'src/keyboard_text.dart';
import 'src/session/greeter.dart';
import 'src/session/session_controller.dart';
import 'src/session/session_overlay.dart';
import 'src/session/settings_view.dart';
import 'src/wallpapers.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await IconLookup.instance.init();
  registerDevDriver();
  if (Platform.environment['KLARA_COMPOSITOR'] == '1') KeyboardTextInput.install();
  runApp(Platform.environment['KLARA_GREETER'] == '1' ? const GreeterApp() : const SoraApp());
}

class SoraApp extends StatefulWidget {
  const SoraApp({super.key});

  @override
  State<SoraApp> createState() => _SoraAppState();
}

class _SoraAppState extends State<SoraApp> {
  final PodService _pods = PodService();
  final SessionService _sessionService = SessionService();
  late final SimulatedShell _shell = _createShell(_pods);

  /// Inside the Klara compositor (it sets `KLARA_COMPOSITOR=1`) windows are
  /// real Wayland clients; anywhere else they are simulated.
  static SimulatedShell _createShell(PodService pods) {
    final env = Platform.environment;
    if (env['KLARA_COMPOSITOR'] == '1') {
      return WaylandShell(catalog: klaraCatalog(env), pinned: klaraPinned(env), pods: pods);
    }
    return SimulatedShell(catalog: demoCatalog, pinned: demoPinned);
  }
  late final SkalService _skal = SkalService(shell: _shell);
  late final FinderService _finder = FinderService(
    shell: _shell,
    files: LocalFileProvider()
      ..ensurePlaces()
      ..appInfo = (path) {
        final app = _pods.appAt(path);
        return app == null ? null : (name: app.name, icon: app.iconPath);
      },
    pods: _pods,
    // Programs that need a terminal are started in one by the `skal` command.
    terminal: switch (Platform.environment['KLARA_TERMINAL']) {
      final t? when t.trim().isNotEmpty => t.trim().split(RegExp(' +')),
      _ => [findSkal() ?? 'skal'],
    },
    onOpenTerminal: (dir) => _skal.open(directory: dir),
  );
  late final SessionController _session = SessionController(
    shell: _shell,
    finder: _finder,
    service: _sessionService,
    pods: _pods,
    endSession: () {
      final s = _shell;
      s is WaylandShell ? s.shutdown() : exit(0);
    },
  );
  late final KlaraApplets _applets = KlaraApplets(
    scale: switch (_shell) {
      final WaylandShell s => DisplayScale(read: () => s.scale, write: s.setScale),
      _ => null,
    },
    keyboard: switch (_shell) {
      final WaylandShell s => KeyboardService(configure: s.configureKeyboard, select: s.selectKeyboardGroup),
      // In a window the host's layout types.
      _ => KeyboardService(configure: ({required layouts, required variants, required options, required rate, required delay}) async => false, select: (_) async {}),
    },
  );

  late final Wallpapers _wallpapers = Wallpapers(chosen: _applets.appearance.wallpaper, onChosen: (id) => _applets.appearance.wallpaper = id);

  /// What other programs find on the session D-Bus.
  late final FreedesktopServices _freedesktop = FreedesktopServices(
    applets: _applets.host,
    notifications: NotificationService(activationToken: () async => switch (_shell) { final WaylandShell s => s.activationToken(), _ => null })
      ..onOpen = (n) {
        if (_sender(n) case final app?) _shell.activate(app.id);
      },
    iconOf: (n) => n.icon.isNotEmpty ? n.icon : _sender(n)?.iconName ?? n.desktopEntry ?? '',
    files: FileManagerService(
      showFolder: _finder.openFolder,
      showItems: (folder, items) => _finder.openFolder(folder, select: items),
      showInfo: _finder.showInfoOf,
    ),
    screenSaver: ScreenSaverService(lock: _session.lock, onActivity: _session.userActive),
  );

  /// The app behind a notification, by its desktop file or its name.
  AppEntry? _sender(AppNotification n) {
    final entry = n.desktopEntry?.toLowerCase(), name = n.appName.toLowerCase();
    return _shell.catalog.where((a) => a.id.toLowerCase() == entry).firstOrNull ?? _shell.catalog.where((a) => name.isNotEmpty && a.name.toLowerCase() == name).firstOrNull;
  }

  void _screenNeeded() => _session.awake = _freedesktop.screenSaver.inhibited;
  void _lockChanged() => _freedesktop.screenSaver.active = _session.locked;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKey);
    _session.restore();
    _freedesktop.screenSaver.addListener(_screenNeeded);
    _session.addListener(_lockChanged);
    // In a window on another desktop these are that desktop's.
    if (Platform.environment['KLARA_COMPOSITOR'] == '1') _freedesktop.start();
    _skal.listen();
    _applets.host.onOpenSettings = (page) {
      settingsPage.value = page;
      _shell.activate(settingsAppId);
    };
    if (_shell case final WaylandShell s) {
      s.onKeyboardGroup = _applets.keyboard.groupChanged;
      s.addListener(_windowKeyboard);
    }
  }

  void _windowKeyboard() {
    if (!_shell.shellTakesKeyboard) _applets.keyboard.windowFocused(_shell.focusedWindow?.id);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    _shell.removeListener(_windowKeyboard);
    _session.removeListener(_lockChanged);
    _freedesktop.dispose();
    _wallpapers.dispose();
    _applets.dispose();
    _session.dispose();
    _sessionService.dispose();
    _finder.dispose();
    _skal.dispose();
    _shell.dispose();
    _pods.dispose();
    super.dispose();
  }

  void _onSystemAction(String id) {
    switch (id) {
      case 'lock':
        _session.lock();
      case 'logout':
        _session.leave(Leave.logout);
      case 'restart':
        _session.leave(Leave.restart);
      case 'shutdown':
        _session.leave(Leave.shutdown);
      case 'sleep':
        _session.sleep();
      default:
        debugPrint('[Sora] system action: $id');
    }
  }

  /// Global shell keys. On Klara the compositor delivers these before any
  /// client; here they come from the host window. Ctrl stands in for the
  /// macOS Control key (Spaces, Mission Control) on a development host.
  bool _onKey(KeyEvent event) {
    if (_applets.handleKey(event) || _freedesktop.mediaApplet.handleKey(event)) return true; // also on the lock screen
    if (event is KeyUpEvent) return false;
    // The lock screen and session dialogs have the keyboard to themselves.
    if (_session.locked || _session.dialog != null || _sessionService.authRequests.isNotEmpty) return false;
    final kb = HardwareKeyboard.instance;
    final key = event.logicalKey;
    final down = event is KeyDownEvent;
    final ctrl = kb.isControlPressed && !kb.isAltPressed;
    if (kb.isMetaPressed && key == LogicalKeyboardKey.keyQ && (ctrl || kb.isShiftPressed)) {
      if (down) _onSystemAction(ctrl ? 'lock' : 'logout');
      return true;
    }
    if (key == LogicalKeyboardKey.f4 && !kb.isAltPressed && _finder.dialog == null) {
      if (down) _shell.setLaunchpad(!_shell.launchpadOpen);
      return true;
    }
    // Modal Finder sheets and text fields (rename, search) get keys first.
    if (_finder.dialog != null) return _finder.handleKey(event);
    if (FinderService.textInputActive && key != LogicalKeyboardKey.f3) return false;

    final inTerminal = _skal.focused;
    if (ctrl && kb.isShiftPressed && !inTerminal) {
      if (key == LogicalKeyboardKey.keyT) {
        if (down) _applets.appearance.reduceTransparency = !_applets.appearance.reduceTransparency;
        return true;
      }
      if (key == LogicalKeyboardKey.keyD) {
        if (down) _applets.appearance.dark = !_applets.appearance.dark;
        return true;
      }
    }
    if (ctrl && !kb.isShiftPressed) {
      if (key == LogicalKeyboardKey.arrowLeft || key == LogicalKeyboardKey.arrowRight) {
        final d = key == LogicalKeyboardKey.arrowLeft ? -1 : 1;
        final target = _shell.currentSpace + d;
        if (target >= 0 && target < _shell.spaceCount) _shell.switchSpace(target);
        return true;
      }
      if (key == LogicalKeyboardKey.arrowUp) {
        if (down) _toggleExpose(null);
        return true;
      }
      if (key == LogicalKeyboardKey.arrowDown) {
        if (down) _toggleExpose(_shell.focusedAppId);
        return true;
      }
    }
    if (key == LogicalKeyboardKey.f3) {
      if (down) _toggleExpose(null);
      return true;
    }
    if (_shell.launchpadOpen) return false; // its search field has them
    // Quick Look and Get Info may be up; else a terminal gets every key.
    if (inTerminal && !_finder.overlayOpen) return false;
    if (_finder.handleKey(event)) return true;
    if (key == LogicalKeyboardKey.escape && _shell.exposeActive) {
      _shell.dismissExpose();
      return true;
    }
    return false;
  }

  void _toggleExpose(String? appId) {
    if (_shell.exposeActive && _shell.exposedAppId == appId) {
      _shell.dismissExpose();
    } else {
      _shell.requestExpose(appId);
    }
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Klara',
      debugShowCheckedModeBanner: false,
      color: const Color(0xFF000000),
      // GlassSettings / text style wrap the Navigator so overlay menus see them too.
      builder: (context, child) => ValueListenableBuilder(
        valueListenable: _applets.appearance.glass,
        builder: (_, glass, child) => GlassSettings(data: glass, child: child!),
        child: DefaultTextStyle(
          style: KlaraTokens.text,
          child: WallpaperScope(
            wallpapers: _wallpapers,
            child: SessionOverlay(controller: _session, keyboard: _applets.keyboard, child: child!),
          ),
        ),
      ),
      home: Desktop(shell: _shell, finder: _finder, pods: _pods, session: _session, skal: _skal, applets: _applets, freedesktop: _freedesktop, onSystemAction: _onSystemAction),
    );
  }
}
