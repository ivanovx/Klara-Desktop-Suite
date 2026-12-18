import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:klara_core/klara_core.dart';
import 'package:klara_ui/klara_ui.dart';

/// Stand-in window chrome so focus, menus, resize, zoom and fullscreen can be
/// exercised. On Klara the body becomes the client's surface texture and the
/// chrome stays server-side (or is dropped for CSD clients).
class SimWindow extends StatelessWidget {
  const SimWindow({super.key, required this.window, required this.app, required this.focused, required this.shell});

  final ShellWindow window;
  final AppEntry? app;
  final bool focused;
  final ShellController shell;

  static const radius = 16.0;
  static const minSize = Size(380, 260);

  @override
  Widget build(BuildContext context) {
    final isFinder = window.appId == finderAppId;
    final fs = window.fullscreen;
    final r = fs ? 0.0 : radius;

    Widget titleBar = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onPanUpdate: (d) => shell.moveWindow(window.id, d.delta),
      onDoubleTap: () => shell.toggleZoom(window.id),
      child: Container(
        height: 52,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        alignment: Alignment.centerLeft,
        child: Row(
          children: [
            if (!isFinder) ...[
              TrafficLights(focused: focused, shell: shell, window: window),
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
    );

    final body = Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (isFinder) _Sidebar(focused: focused, shell: shell, window: window),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              titleBar,
              Container(height: 1, color: const Color(0x14000000)),
              Expanded(child: _Body(app: app, isFinder: isFinder, window: window)),
            ],
          ),
        ),
      ],
    );

    final framed = Listener(
      onPointerDown: (_) => shell.focusWindow(window.id),
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(r),
          boxShadow: fs
              ? null
              : [
                  BoxShadow(
                    color: const Color(0xFF000000).withValues(alpha: focused ? 0.35 : 0.18),
                    blurRadius: focused ? 48 : 24,
                    offset: Offset(0, focused ? 18 : 8),
                  ),
                ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(r),
          child: ColoredBox(color: const Color(0xFFFBFBFD), child: body),
        ),
      ),
    );

    if (fs) return framed;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned.fill(child: framed),
        ..._ResizeHandles.build(window, shell),
      ],
    );
  }
}

/// Invisible grips along the edges (6 px) and corners (14 px), sitting just
/// outside the window like macOS so they don't steal clicks from content.
abstract final class _ResizeHandles {
  static const double edge = 6, corner = 14;

  static List<Widget> build(ShellWindow w, ShellController shell) {
    Widget grip(Alignment side, MouseCursor cursor, {double? l, double? t, double? r, double? b, double? width, double? height}) {
      return Positioned(
        left: l,
        top: t,
        right: r,
        bottom: b,
        width: width,
        height: height,
        child: MouseRegion(
          cursor: cursor,
          child: _Grip(side: side, window: w, shell: shell),
        ),
      );
    }

    // Grips sit on the inner edge: Flutter only hit-tests inside a box's
    // bounds, so grips outside the window would never receive the pointer.
    // (The compositor can later extend the input region outward instead.)
    const e = edge, c = corner;
    return [
      grip(Alignment.centerLeft, SystemMouseCursors.resizeLeftRight, l: 0, t: c, b: c, width: e),
      grip(Alignment.centerRight, SystemMouseCursors.resizeLeftRight, r: 0, t: c, b: c, width: e),
      grip(Alignment.topCenter, SystemMouseCursors.resizeUpDown, t: 0, l: c, r: c, height: e * 0.6),
      grip(Alignment.bottomCenter, SystemMouseCursors.resizeUpDown, b: 0, l: c, r: c, height: e),
      grip(Alignment.topLeft, SystemMouseCursors.resizeUpLeftDownRight, l: 0, t: 0, width: c, height: c * 0.6),
      grip(Alignment.topRight, SystemMouseCursors.resizeUpRightDownLeft, r: 0, t: 0, width: c, height: c * 0.6),
      grip(Alignment.bottomLeft, SystemMouseCursors.resizeUpRightDownLeft, l: 0, b: 0, width: c, height: c),
      grip(Alignment.bottomRight, SystemMouseCursors.resizeUpLeftDownRight, r: 0, b: 0, width: c, height: c),
    ];
  }
}

class _Grip extends StatefulWidget {
  const _Grip({required this.side, required this.window, required this.shell});

  final Alignment side;
  final ShellWindow window;
  final ShellController shell;

  @override
  State<_Grip> createState() => _GripState();
}

class _GripState extends State<_Grip> {
  Rect? _start;
  Offset _total = Offset.zero;

  /// New rect for a drag of [d] on [side], keeping the opposite edge fixed
  /// and respecting [SimWindow.minSize] and the top of the work area.
  static Rect resized(Rect r, Alignment side, Offset d, double minTop) {
    var l = r.left, t = r.top, rr = r.right, b = r.bottom;
    if (side.x < 0) l = (l + d.dx).clamp(double.negativeInfinity, rr - SimWindow.minSize.width);
    if (side.x > 0) rr = (rr + d.dx).clamp(l + SimWindow.minSize.width, double.infinity);
    if (side.y < 0) t = (t + d.dy).clamp(minTop, b - SimWindow.minSize.height);
    if (side.y > 0) b = (b + d.dy).clamp(t + SimWindow.minSize.height, double.infinity);
    return Rect.fromLTRB(l, t, rr, b);
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onPanStart: (_) {
        _start = widget.window.rect;
        _total = Offset.zero;
        widget.shell.focusWindow(widget.window.id);
      },
      onPanUpdate: (d) {
        final start = _start;
        if (start == null) return;
        _total += d.delta;
        widget.shell.resizeWindow(
          widget.window.id,
          resized(start, widget.side, _total, widget.shell.workArea.top),
        );
      },
      onPanEnd: (_) => _start = null,
    );
  }
}

class TrafficLights extends StatefulWidget {
  const TrafficLights({super.key, required this.focused, required this.shell, required this.window});

  final bool focused;
  final ShellController shell;
  final ShellWindow window;

  @override
  State<TrafficLights> createState() => _TrafficLightsState();
}

class _TrafficLightsState extends State<TrafficLights> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    const grey = Color(0xFFD0D0D4);
    final active = widget.focused || _hover;
    Widget dot(Color c, String glyph, VoidCallback onTap) => GestureDetector(
          onTap: onTap,
          child: Container(
            width: 13,
            height: 13,
            margin: const EdgeInsets.only(right: 8),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: active ? c : grey,
              shape: BoxShape.circle,
              border: Border.all(color: const Color(0x1F000000), width: 0.5),
            ),
            child: _hover
                ? Text(
                    glyph,
                    style: const TextStyle(fontSize: 9, height: 1, color: Color(0x99000000), fontWeight: FontWeight.w700),
                  )
                : null,
          ),
        );
    final w = widget.window;
    final s = widget.shell;
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          dot(const Color(0xFFFF5F57), '×', () => s.closeWindow(w.id)),
          dot(const Color(0xFFFEBC2E), '–', () => s.minimizeWindow(w.id)),
          // Green: fullscreen; with ⌥ (Alt) held: zoom — as on macOS.
          dot(const Color(0xFF28C840), w.fullscreen ? '↙' : '↗', () {
            final alt = HardwareKeyboard.instance.isAltPressed;
            alt ? s.toggleZoom(w.id) : s.toggleFullscreen(w.id);
          }),
        ],
      ),
    );
  }
}

class _Sidebar extends StatelessWidget {
  const _Sidebar({required this.focused, required this.shell, required this.window});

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
            Flexible(child: Text(label, style: item, overflow: TextOverflow.ellipsis)),
          ]),
        );
    return Padding(
      padding: const EdgeInsets.all(8),
      child: GlassSurface(
        borderRadius: BorderRadius.circular(SimWindow.radius - 8),
        elevation: 0,
        tint: const Color(0xFFE9E9EE),
        child: SizedBox(
          width: 180,
          child: ClipRect(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onPanUpdate: (d) => shell.moveWindow(window.id, d.delta),
                  onDoubleTap: () => shell.toggleZoom(window.id),
                  child: Container(
                    height: 40,
                    padding: const EdgeInsets.only(left: 12),
                    alignment: Alignment.centerLeft,
                    child: TrafficLights(focused: focused, shell: shell, window: window),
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
      ),
    );
  }
}

class _Body extends StatelessWidget {
  const _Body({required this.app, required this.isFinder, required this.window});

  final AppEntry? app;
  final bool isFinder;
  final ShellWindow window;

  @override
  Widget build(BuildContext context) {
    final a = app;
    final r = window.rect;
    final mode = window.fullscreen ? 'fullscreen' : (window.zoomed ? 'zoomed' : 'window');
    return ClipRect(
      child: OverflowBox(
        maxHeight: double.infinity,
        child: Center(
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
                '${r.width.round()} × ${r.height.round()}  ·  $mode',
                style: KlaraTokens.text.copyWith(fontSize: 12, color: const Color(0x80000000)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
