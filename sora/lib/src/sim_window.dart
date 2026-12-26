import 'package:flutter/widgets.dart';
import 'package:klara_core/klara_core.dart';
import 'package:klara_ui/klara_ui.dart';

/// Stand-in window chrome so focus, menus, resize, zoom and fullscreen can be
/// exercised. On Klara the body becomes the client's surface texture and the
/// chrome stays server-side (or is dropped for CSD clients).
/// Body of a window drawn by the shell itself (Finder). It draws its own
/// title bar / toolbar with [TrafficLights] and [WindowDragArea].
typedef WindowContentBuilder = Widget Function(BuildContext context, ShellWindow window, bool focused);

class SimWindow extends StatelessWidget {
  const SimWindow({
    super.key,
    required this.window,
    required this.app,
    required this.focused,
    required this.shell,
    this.content,
    this.body,
  });

  final ShellWindow window;
  final AppEntry? app;
  final bool focused;
  final ShellController shell;
  final WindowContentBuilder? content;

  /// Replaces the placeholder body below the standard title bar (a client
  /// surface on Klara).
  final Widget? body;

  static const radius = 16.0;
  static const minSize = Size(380, 260);

  @override
  Widget build(BuildContext context) {
    final fs = window.fullscreen;
    final r = fs ? 0.0 : radius;

    final titleBar = WindowDragArea(
      shell: shell,
      window: window,
      child: Container(
        height: 52,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        alignment: Alignment.centerLeft,
        child: Row(
          children: [
            TrafficLights(focused: focused, shell: shell, window: window),
            const SizedBox(width: 18),
            Flexible(
              child: Text(
                window.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: KlaraTokens.text.copyWith(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: focused ? const Color(0xE0000000) : const Color(0x66000000),
                ),
              ),
            ),
          ],
        ),
      ),
    );

    final inner = content?.call(context, window, focused) ??
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            titleBar,
            Container(height: 1, color: const Color(0x14000000)),
            Expanded(child: body ?? _Body(app: app, window: window)),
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
          child: ColoredBox(color: const Color(0xFFFBFBFD), child: inner),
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
      // Alpha 1/255: invisible, but not a "hole", so over a client the
      // compositor still gives the grip to the shell.
      child: const ColoredBox(color: Color(0x01000000)),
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

class _Body extends StatelessWidget {
  const _Body({required this.app, required this.window});

  final AppEntry? app;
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
                a?.name ?? '',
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
