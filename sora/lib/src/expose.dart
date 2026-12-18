import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:klara_core/klara_core.dart';
import 'package:klara_ui/klara_ui.dart';

/// App Exposé: the windows of one app spread out; click one to bring it
/// front, click the background to leave.
class ExposeOverlay extends StatelessWidget {
  const ExposeOverlay({super.key, required this.shell});

  final ShellController shell;

  @override
  Widget build(BuildContext context) {
    final appId = shell.exposedAppId!;
    final app = shell.appById(appId);
    final wins = shell.windows.where((w) => w.appId == appId).toList();
    final label = KlaraTokens.text.copyWith(color: const Color(0xFFFFFFFF), fontSize: 13, shadows: KlaraTokens.textOnWallpaperShadow);

    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: KlaraTokens.medium,
      curve: Curves.easeOutCubic,
      builder: (context, t, child) => Opacity(opacity: t, child: child),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: shell.dismissExpose,
        child: ClipRect(
          child: BackdropFilter(
            filter: ui.ImageFilter.blur(sigmaX: 16, sigmaY: 16),
            child: ColoredBox(
              color: const Color(0x40000000),
              child: Center(
                child: wins.isEmpty
                    ? Text('No windows', style: label)
                    : Wrap(
                        spacing: 32,
                        runSpacing: 32,
                        alignment: WrapAlignment.center,
                        children: [
                          for (final w in wins)
                            GestureDetector(
                              onTap: () {
                                w.minimized ? shell.restoreWindow(w.id) : shell.focusWindow(w.id);
                                shell.dismissExpose();
                              },
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Container(
                                    width: 280,
                                    height: 175,
                                    decoration: BoxDecoration(
                                      color: const Color(0xF2FBFBFD),
                                      borderRadius: BorderRadius.circular(12),
                                      boxShadow: const [BoxShadow(color: Color(0x55000000), blurRadius: 30, offset: Offset(0, 12))],
                                    ),
                                    child: Center(child: app == null ? null : AppIcon(iconName: app.iconName, size: 64)),
                                  ),
                                  const SizedBox(height: 10),
                                  Text(w.title + (w.minimized ? '  (minimized)' : ''), style: label),
                                ],
                              ),
                            ),
                        ],
                      ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
