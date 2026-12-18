import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:klara_core/klara_core.dart';
import 'package:klara_ui/klara_ui.dart';

import 'src/catalog.dart';
import 'src/desktop.dart';

void main() => runApp(const SoraApp());

class SoraApp extends StatefulWidget {
  const SoraApp({super.key});

  @override
  State<SoraApp> createState() => _SoraAppState();
}

class _SoraAppState extends State<SoraApp> {
  final SimulatedShell _shell = SimulatedShell(catalog: demoCatalog, pinned: demoPinned);
  GlassSettingsData _glass = const GlassSettingsData();

  @override
  void dispose() {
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
      home: CallbackShortcuts(
        bindings: {
          // Developer toggles until System Settings exists.
          const SingleActivator(LogicalKeyboardKey.keyT, control: true, shift: true): () =>
              _onSystemAction('cc_reduce_transparency'),
          const SingleActivator(LogicalKeyboardKey.keyD, control: true, shift: true): () =>
              _onSystemAction('cc_dark'),
          const SingleActivator(LogicalKeyboardKey.escape): _shell.dismissExpose,
        },
        child: Focus(autofocus: true, child: Desktop(shell: _shell, onSystemAction: _onSystemAction)),
      ),
    );
  }
}
