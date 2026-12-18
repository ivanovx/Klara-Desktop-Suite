import 'package:flutter/widgets.dart';
import 'package:klara_core/klara_core.dart';
import 'package:klara_ui/klara_ui.dart';

/// Stand-in windows so focus, menus and minimize can be exercised.
/// On Klara each becomes an xdg_toplevel rendered through a Texture.
class WindowLayer extends StatelessWidget {
  const WindowLayer({super.key, required this.shell});

  final ShellController shell;

  @override
  Widget build(BuildContext context) {
    final visible = shell.windows.where((w) => !w.minimized).toList();
    return Stack(
      children: [
        for (final w in visible)
          Positioned.fromRect(
            key: ValueKey(w.id),
            rect: w.rect,
            child: SimWindow(
              window: w,
              app: shell.appById(w.appId),
              focused: identical(w, visible.last) && shell.focusedAppId == w.appId,
              shell: shell,
            ),
          ),
      ],
    );
  }
}

class SimWindow extends StatelessWidget {
  const SimWindow({super.key, required this.window, required this.app, required this.focused, required this.shell});

  final ShellWindow window;
  final AppEntry? app;
  final bool focused;
  final ShellController shell;

  static const _radius = 16.0;

  @override
  Widget build(BuildContext context) {
    final isFinder = window.appId == finderAppId;
    return Listener(
      onPointerDown: (_) => shell.focusWindow(window.id),
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(_radius),
          boxShadow: [
            BoxShadow(
              color: const Color(0xFF000000).withValues(alpha: focused ? 0.35 : 0.18),
              blurRadius: focused ? 48 : 24,
              offset: Offset(0, focused ? 18 : 8),
            ),
          ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(_radius),
          child: ColoredBox(
            color: const Color(0xFFFBFBFD),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (isFinder) _Sidebar(onTitleDrag: _drag, focused: focused, shell: shell, window: window),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      GestureDetector(
                        onPanUpdate: (d) => _drag(d.delta),
                        child: Container(
                          height: 52,
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          color: const Color(0xFFFBFBFD),
                          child: Row(
                            children: [
                              if (!isFinder) ...[
                                _TrafficLights(focused: focused, shell: shell, window: window),
                                const SizedBox(width: 18),
                              ],
                              Text(
                                isFinder ? 'Recents' : window.title,
                                style: KlaraTokens.text.copyWith(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                  color: focused ? const Color(0xE0000000) : const Color(0x66000000),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      Container(height: 1, color: const Color(0x14000000)),
                      Expanded(child: _Body(app: app, isFinder: isFinder)),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _drag(Offset delta) => shell.moveWindow(window.id, delta);
}

class _TrafficLights extends StatelessWidget {
  const _TrafficLights({required this.focused, required this.shell, required this.window});

  final bool focused;
  final ShellController shell;
  final ShellWindow window;

  @override
  Widget build(BuildContext context) {
    const grey = Color(0xFFD0D0D4);
    Widget dot(Color c, VoidCallback onTap) => GestureDetector(
          onTap: onTap,
          child: Container(
            width: 12,
            height: 12,
            margin: const EdgeInsets.only(right: 8),
            decoration: BoxDecoration(
              color: focused ? c : grey,
              shape: BoxShape.circle,
              border: Border.all(color: const Color(0x1F000000), width: 0.5),
            ),
          ),
        );
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        dot(const Color(0xFFFF5F57), () => shell.closeWindow(window.id)),
        dot(const Color(0xFFFEBC2E), () => shell.minimizeWindow(window.id)),
        dot(const Color(0xFF28C840), () {}),
      ],
    );
  }
}

class _Sidebar extends StatelessWidget {
  const _Sidebar({required this.onTitleDrag, required this.focused, required this.shell, required this.window});

  final ValueChanged<Offset> onTitleDrag;
  final bool focused;
  final ShellController shell;
  final ShellWindow window;

  @override
  Widget build(BuildContext context) {
    final head = KlaraTokens.text.copyWith(fontSize: 11, fontWeight: FontWeight.w600, color: const Color(0x66000000));
    final item = KlaraTokens.text.copyWith(fontSize: 13, color: const Color(0xD9000000));
    Widget row(String label, String icon, {bool selected = false}) => Container(
          height: 28,
          margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
          padding: const EdgeInsets.symmetric(horizontal: 8),
          decoration: BoxDecoration(
            color: selected ? const Color(0x14000000) : null,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(children: [
            AppIcon(iconName: icon, size: 16),
            const SizedBox(width: 8),
            Text(label, style: item),
          ]),
        );
    return Padding(
      padding: const EdgeInsets.all(8),
      child: GlassSurface(
        borderRadius: BorderRadius.circular(SimWindow._radius - 8),
        elevation: 0,
        tint: const Color(0xFFE9E9EE),
        child: SizedBox(
          width: 180,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              GestureDetector(
                onPanUpdate: (d) => onTitleDrag(d.delta),
                child: Container(
                  height: 40,
                  padding: const EdgeInsets.only(left: 12),
                  alignment: Alignment.centerLeft,
                  color: const Color(0x00000000),
                  child: _TrafficLights(focused: focused, shell: shell, window: window),
                ),
              ),
              Padding(padding: const EdgeInsets.fromLTRB(16, 6, 0, 4), child: Text('Favourites', style: head)),
              row('Recents', 'system-file-manager', selected: true),
              row('Applications', 'appgrid'),
              row('Documents', 'libreoffice-writer'),
              row('Downloads', 'folder-download'),
              Padding(padding: const EdgeInsets.fromLTRB(16, 12, 0, 4), child: Text('Locations', style: head)),
              row('Trash', 'user-trash'),
            ],
          ),
        ),
      ),
    );
  }
}

class _Body extends StatelessWidget {
  const _Body({required this.app, required this.isFinder});

  final AppEntry? app;
  final bool isFinder;

  @override
  Widget build(BuildContext context) {
    final a = app;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (a != null) AppIcon(iconName: a.iconName, size: 72),
          const SizedBox(height: 12),
          Text(
            isFinder ? 'Desktop host' : (a?.name ?? ''),
            style: KlaraTokens.text.copyWith(fontSize: 15, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 4),
          Text(
            'Simulated window — becomes a Wayland surface texture',
            style: KlaraTokens.text.copyWith(fontSize: 12, color: const Color(0x80000000)),
          ),
        ],
      ),
    );
  }
}
