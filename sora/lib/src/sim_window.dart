import 'package:flutter/widgets.dart';
import 'package:klara_core/klara_core.dart';
import 'package:klara_ui/klara_ui.dart';

/// Stand-in window chrome so focus, menus, resize, zoom and fullscreen can be
/// exercised. On Klara the body is the client (`ClientSurface`) and the
/// chrome stays server-side; a client with a title bar of its own gets only
/// corners, shadow and grips.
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
    this.ownTitleBar = false,
    this.revealTitle = false,
  });

  final ShellWindow window;
  final AppEntry? app;
  final bool focused;
  final ShellController shell;
  final WindowContentBuilder? content;

  /// Replaces the placeholder body below the standard title bar (a client
  /// surface on Klara).
  final Widget? body;

  /// The client draws its title bar itself, [body] is the whole window.
  final bool ownTitleBar;

  /// In fullscreen: the title bar is wanted now.
  final bool revealTitle;

  static const radius = 16.0;
  static const _paper = Color(0xFFFBFBFD);

  @override
  Widget build(BuildContext context) {
    final fs = window.fullscreen;
    final r = fs ? 0.0 : radius;

    final titleBar = WindowDragArea(
      shell: shell,
      window: window,
      child: Container(
        height: 52,
        color: _paper,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        alignment: Alignment.centerLeft,
        child: Row(
          children: [
            TrafficLights(focused: focused, shell: shell, window: window),
            const SizedBox(width: 18),
            Expanded(
                child: Text(
              window.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: KlaraTokens.text.copyWith(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: focused ? const Color(0xE0000000) : const Color(0x66000000),
              ),
            )),
          ],
        ),
      ),
    );

    final client = body;
    final inner = client != null && ownTitleBar
        ? client
        : client != null && fs
            ? _TitleOnDemand(shown: revealTitle, bar: titleBar, child: client)
            : content?.call(context, window, focused) ??
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            titleBar,
            const ColoredBox(color: _paper, child: ColoredBox(color: Color(0x14000000), child: SizedBox(height: 1, width: double.infinity))),
            Expanded(child: client ?? _Body(app: app, window: window)),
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
          // Nothing behind a client: at the round corners, where pixels are
          // only partly covered, it would shine through as a light rim.
          child: client != null ? inner : ColoredBox(color: _paper, child: inner),
        ),
      ),
    );

    if (fs || shell.sizeLimits(window.id).fixed) return framed;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned.fill(child: framed),
        ..._ResizeHandles.build(window, shell),
      ],
    );
  }
}

/// A client that fills the screen. The title bar comes down below the Pane
/// when the pointer touches the top edge, as on macOS.
class _TitleOnDemand extends StatelessWidget {
  const _TitleOnDemand({required this.shown, required this.bar, required this.child});

  final bool shown;
  final Widget bar;
  final Widget child;

  @override
  Widget build(BuildContext context) => Stack(
        fit: StackFit.expand,
        children: [
          child,
          AnimatedPositioned(
            duration: KlaraTokens.medium,
            curve: Curves.easeOutCubic,
            top: shown ? KlaraTokens.paneHeight : -60,
            left: 0,
            right: 0,
            child: DecoratedBox(
              decoration: const BoxDecoration(
                color: Color(0xFFFBFBFD),
                border: Border(bottom: BorderSide(color: Color(0x1F000000))),
              ),
              child: bar,
            ),
          ),
        ],
      );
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
          widget.shell
              .sizeLimits(widget.window.id)
              .resize(start, widget.side, _total, top: widget.shell.workArea.top),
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
