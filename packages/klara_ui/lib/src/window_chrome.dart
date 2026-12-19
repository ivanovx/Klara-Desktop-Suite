import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:klara_core/klara_core.dart';

/// Area that moves its window when dragged and zooms it on double-click
/// (title bars, toolbars, Finder's sidebar header).
///
/// Double-clicks are counted from plain taps instead of using a
/// double-tap recognizer: that one holds the gesture arena and would delay
/// every tap on buttons inside the area by the double-tap timeout.
class WindowDragArea extends StatefulWidget {
  const WindowDragArea({super.key, required this.shell, required this.window, required this.child});

  final ShellController shell;
  final ShellWindow window;
  final Widget child;

  @override
  State<WindowDragArea> createState() => _WindowDragAreaState();
}

class _WindowDragAreaState extends State<WindowDragArea> {
  Duration? _lastTap;
  Offset _lastPos = Offset.zero;

  void _tap(TapUpDetails d) {
    final now = Duration(microseconds: DateTime.now().microsecondsSinceEpoch);
    final last = _lastTap;
    if (last != null && now - last < const Duration(milliseconds: 450) && (d.globalPosition - _lastPos).distance < 6) {
      _lastTap = null;
      widget.shell.toggleZoom(widget.window.id);
      return;
    }
    _lastTap = now;
    _lastPos = d.globalPosition;
  }

  @override
  Widget build(BuildContext context) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onPanUpdate: (d) => widget.shell.moveWindow(widget.window.id, d.delta),
        // Only wins when no button inside claimed the tap.
        onTapUp: _tap,
        child: widget.child,
      );
}

/// Close / minimize / fullscreen buttons.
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
    Widget dot(Color c, String glyph, VoidCallback? onTap) => GestureDetector(
          onTap: onTap,
          child: Container(
            width: 13,
            height: 13,
            margin: const EdgeInsets.only(right: 8),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: active && onTap != null ? c : grey,
              shape: BoxShape.circle,
              border: Border.all(color: const Color(0x1F000000), width: 0.5),
            ),
            child: _hover && onTap != null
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
          // A dialog goes into the Dock with its window, not alone.
          dot(const Color(0xFFFEBC2E), '–', s.parentOf(w.id) != null ? null : () => s.minimizeWindow(w.id)),
          // Green: fullscreen; with ⌥ (Alt) held: zoom — as on macOS. Grey on
          // a window that cannot change its size.
          dot(const Color(0xFF28C840), w.fullscreen ? '↙' : '↗', s.sizeLimits(w.id).fixed ? null : () {
            final alt = HardwareKeyboard.instance.isAltPressed;
            alt ? s.toggleZoom(w.id) : s.toggleFullscreen(w.id);
          }),
        ],
      ),
    );
  }
}
