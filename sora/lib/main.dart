import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:klara_core/klara_core.dart';
import 'package:klara_finder/klara_finder.dart';
import 'package:klara_ui/klara_ui.dart';
import 'package:klara_wayland/klara_wayland.dart';

import 'src/catalog.dart';
import 'src/desktop.dart';
import 'src/dev_driver.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await IconLookup.instance.init();
  registerDevDriver();
  runApp(const SoraApp());
}

class SoraApp extends StatefulWidget {
  const SoraApp({super.key});

  @override
  State<SoraApp> createState() => _SoraAppState();
}

class _SoraAppState extends State<SoraApp> {
  final SimulatedShell _shell = _createShell();

  /// Inside the Klara compositor (it sets `KLARA_COMPOSITOR=1`) windows are
  /// real Wayland clients; anywhere else they are simulated.
  static SimulatedShell _createShell() {
    final env = Platform.environment;
    if (env['KLARA_COMPOSITOR'] == '1') {
      return WaylandShell(catalog: klaraCatalog(env), pinned: klaraPinned(env));
    }
    return SimulatedShell(catalog: demoCatalog, pinned: demoPinned);
  }
  late final FinderService _finder = FinderService(
    shell: _shell,
    files: LocalFileProvider()..ensurePlaces(),
    terminal: (Platform.environment['KLARA_TERMINAL'] ?? 'foot').split(' ').where((s) => s.isNotEmpty).toList(),
  );
  GlassSettingsData _glass = const GlassSettingsData();

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKey);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    _finder.dispose();
    _shell.dispose();
    super.dispose();
  }

  void _onSystemAction(String id) {
    switch (id) {
      case 'cc_reduce_transparency':
        setState(() => _glass = _glass.copyWith(reduceTransparency: !_glass.reduceTransparency));
      case 'cc_dark':
        setState(() => _glass = _glass.copyWith(dark: !_glass.dark));
      default:
        debugPrint('[Sora] system action: $id');
    }
  }

  /// Global shell keys. On Klara the compositor delivers these before any
  /// client; here they come from the host window. Ctrl stands in for the
  /// macOS Control key (Spaces, Mission Control) on a development host.
  bool _onKey(KeyEvent event) {
    if (event is KeyUpEvent) return false;
    final kb = HardwareKeyboard.instance;
    final key = event.logicalKey;
    final down = event is KeyDownEvent;
    final ctrl = kb.isControlPressed && !kb.isAltPressed;
    // Modal Finder sheets and text fields (rename, search) get keys first.
    if (_finder.dialog != null) return _finder.handleKey(event);
    if (FinderService.textInputActive && key != LogicalKeyboardKey.f3) return false;

    if (ctrl && kb.isShiftPressed) {
      // Developer toggles until System Settings exists.
      if (key == LogicalKeyboardKey.keyT) {
        if (down) _onSystemAction('cc_reduce_transparency');
        return true;
      }
      if (key == LogicalKeyboardKey.keyD) {
        if (down) _onSystemAction('cc_dark');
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
      builder: (context, child) => GlassSettings(
        data: _glass,
        child: DefaultTextStyle(style: KlaraTokens.text, child: child!),
      ),
      home: Desktop(shell: _shell, finder: _finder, onSystemAction: _onSystemAction),
    );
  }
}
