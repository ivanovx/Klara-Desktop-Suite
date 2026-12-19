import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:klara_core/klara_core.dart';

import 'controls.dart';
import 'glass_settings.dart';
import 'glass_surface.dart';
import 'tokens.dart';

/// A drop-down / context menu panel in Liquid Glass.
///
/// Mouse: hover highlights, click selects. Keyboard: ↑/↓ move the highlight
/// (skipping dividers and disabled items), Enter/Space select, Esc dismisses,
/// ←/→ are forwarded so a menu bar can move to the neighbouring menu.
class GlassMenuPanel extends StatefulWidget {
  const GlassMenuPanel({
    super.key,
    required this.items,
    required this.onSelected,
    this.onDismiss,
    this.onLeft,
    this.onRight,
    this.minWidth = 220,
    this.autofocus = true,
  });

  final List<MenuEntry> items;
  final ValueChanged<MenuAction> onSelected;
  final VoidCallback? onDismiss;
  final VoidCallback? onLeft;
  final VoidCallback? onRight;
  final double minWidth;
  final bool autofocus;

  @override
  State<GlassMenuPanel> createState() => _GlassMenuPanelState();
}

class _GlassMenuPanelState extends State<GlassMenuPanel> {
  int? _highlight;

  /// `autofocus` alone gives way to the menu this one replaces.
  final FocusNode _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    if (!widget.autofocus) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  bool _selectable(int i) {
    final e = widget.items[i];
    return e is MenuAction && e.enabled;
  }

  void _move(int dir) {
    final n = widget.items.length;
    if (n == 0) return;
    var i = _highlight ?? (dir > 0 ? -1 : n);
    for (var step = 0; step < n; step++) {
      i = (i + dir) % n;
      if (i < 0) i += n;
      if (_selectable(i)) {
        setState(() => _highlight = i);
        return;
      }
    }
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowDown) {
      _move(1);
    } else if (key == LogicalKeyboardKey.arrowUp) {
      _move(-1);
    } else if (key == LogicalKeyboardKey.arrowLeft && widget.onLeft != null) {
      widget.onLeft!();
    } else if (key == LogicalKeyboardKey.arrowRight && widget.onRight != null) {
      widget.onRight!();
    } else if (key == LogicalKeyboardKey.escape) {
      widget.onDismiss?.call();
    } else if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.space) {
      final h = _highlight;
      if (h != null && _selectable(h)) widget.onSelected(widget.items[h] as MenuAction);
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final s = GlassSettings.of(context);
    final fg = s.dark ? const Color(0xEBFFFFFF) : const Color(0xE0000000);
    final secondary = fg.withValues(alpha: 0.45);
    final disabled = fg.withValues(alpha: 0.28);

    final rows = <Widget>[];
    for (var i = 0; i < widget.items.length; i++) {
      final entry = widget.items[i];
      switch (entry) {
        case MenuDivider():
          rows.add(Padding(
            padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 10),
            child: Container(height: 1, color: fg.withValues(alpha: 0.10)),
          ));
        case MenuAction():
          final hl = _highlight == i && entry.enabled;
          final color = !entry.enabled ? disabled : (hl ? const Color(0xFFFFFFFF) : fg);
          rows.add(MouseRegion(
            onEnter: (_) => setState(() => _highlight = entry.enabled ? i : null),
            onExit: (_) => setState(() => _highlight = _highlight == i ? null : _highlight),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: entry.enabled ? () => widget.onSelected(entry) : null,
              child: Container(
                height: KlaraTokens.menuItemHeight,
                padding: const EdgeInsets.only(left: 6, right: 10),
                decoration: BoxDecoration(
                  color: hl ? KlaraTokens.accent : null,
                  borderRadius: BorderRadius.circular(KlaraTokens.menuItemRadius),
                ),
                child: Row(
                  children: [
                    SizedBox(
                      width: 18,
                      child: entry.checked ? Text('✓', style: TextStyle(fontSize: 12, color: color)) : null,
                    ),
                    Text.rich(symbolText(entry.label), style: TextStyle(color: color)),
                    const SizedBox(width: 28),
                    const Spacer(),
                    if (entry.shortcut != null)
                      Text.rich(
                        symbolText(entry.shortcut!),
                        style: TextStyle(
                          fontSize: 13,
                          color: hl ? const Color(0xD9FFFFFF) : (entry.enabled ? secondary : disabled),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ));
      }
    }

    return Focus(
      focusNode: _focus,
      onKeyEvent: _onKey,
      child: GlassSurface(
        borderRadius: BorderRadius.circular(KlaraTokens.menuRadius),
        padding: const EdgeInsets.all(5),
        blurSigma: 30,
        child: ConstrainedBox(
          constraints: BoxConstraints(minWidth: widget.minWidth),
          child: IntrinsicWidth(
            child: DefaultTextStyle(
              style: KlaraTokens.text.copyWith(color: fg),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: rows,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Handle to an open glass menu.
class GlassMenuHandle {
  GlassMenuHandle._(this._completer);

  final Completer<MenuAction?> _completer;
  late final OverlayEntry _entry;

  /// Completes with the chosen action, or null when dismissed.
  Future<MenuAction?> get result => _completer.future;

  bool get isOpen => !_completer.isCompleted;

  void close([MenuAction? action]) {
    if (_completer.isCompleted) return;
    _entry.remove();
    _completer.complete(action);
  }
}

/// How a menu sits relative to its anchor point.
enum GlassMenuAlign { start, center, end }

/// Opens a glass menu in the root overlay.
///
/// [anchor] is in global coordinates. With [above] the menu grows upward
/// (Dock); [align] picks which edge of the menu meets anchor.dx.
/// [barrierInsets] leaves a band uncovered by the dismiss barrier so the
/// Pane can switch menus on hover while one is open.
GlassMenuHandle showGlassMenu({
  required BuildContext context,
  required Offset anchor,
  required List<MenuEntry> items,
  bool above = false,
  GlassMenuAlign align = GlassMenuAlign.start,
  EdgeInsets barrierInsets = EdgeInsets.zero,
  VoidCallback? onLeft,
  VoidCallback? onRight,
}) {
  final handle = GlassMenuHandle._(Completer<MenuAction?>());
  final glass = GlassSettings.of(context);
  handle._entry = OverlayEntry(
    builder: (_) => GlassSettings(
      data: glass,
      child: _GlassMenuLayer(
        anchor: anchor,
        items: items,
        above: above,
        align: align,
        barrierInsets: barrierInsets,
        onClose: handle.close,
        onLeft: onLeft,
        onRight: onRight,
      ),
    ),
  );
  Overlay.of(context, rootOverlay: true).insert(handle._entry);
  return handle;
}

/// Opens a panel with any content where [showGlassMenu] would open a menu.
/// [builder] gets a way to close it. ←/→ go to [onLeft]/[onRight] unless a
/// text field wants them.
GlassMenuHandle showGlassPanel({
  required BuildContext context,
  required Offset anchor,
  required Widget Function(BuildContext context, VoidCallback close) builder,
  GlassMenuAlign align = GlassMenuAlign.start,
  EdgeInsets barrierInsets = EdgeInsets.zero,
  VoidCallback? onLeft,
  VoidCallback? onRight,
}) {
  final handle = GlassMenuHandle._(Completer<MenuAction?>());
  final scope = FocusScopeNode();
  handle.result.whenComplete(() => WidgetsBinding.instance.addPostFrameCallback((_) => scope.dispose()));
  handle._entry = OverlayEntry(
    builder: (context) => _GlassMenuLayer(
      anchor: anchor,
      items: const [],
      above: false,
      align: align,
      barrierInsets: barrierInsets,
      onClose: handle.close,
      child: FocusScope(
        node: scope,
        onKeyEvent: (_, e) {
          if (e is KeyUpEvent) return KeyEventResult.ignored;
          final typing = FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<EditableText>() != null;
          if (e.logicalKey == LogicalKeyboardKey.escape) {
            handle.close();
          } else if (!typing && e.logicalKey == LogicalKeyboardKey.arrowLeft && onLeft != null) {
            onLeft();
          } else if (!typing && e.logicalKey == LogicalKeyboardKey.arrowRight && onRight != null) {
            onRight();
          } else {
            return KeyEventResult.ignored;
          }
          return KeyEventResult.handled;
        },
        child: GlassSurface(
          borderRadius: BorderRadius.circular(KlaraTokens.menuRadius + 4),
          padding: const EdgeInsets.all(7),
          blurSigma: 30,
          child: DefaultTextStyle(style: KlaraTokens.text, child: Builder(builder: (context) => builder(context, handle.close))),
        ),
      ),
    ),
  );
  Overlay.of(context, rootOverlay: true).insert(handle._entry);
  // `autofocus` alone gives way to the panel this one replaces.
  WidgetsBinding.instance.addPostFrameCallback((_) {
    if (handle.isOpen) scope.requestFocus();
  });
  return handle;
}

class _GlassMenuLayer extends StatelessWidget {
  const _GlassMenuLayer({
    required this.anchor,
    required this.items,
    required this.above,
    required this.align,
    required this.barrierInsets,
    required this.onClose,
    this.onLeft,
    this.onRight,
    this.child,
  });

  /// Instead of a menu of [items].
  final Widget? child;
  final Offset anchor;
  final List<MenuEntry> items;
  final bool above;
  final GlassMenuAlign align;
  final EdgeInsets barrierInsets;
  final void Function([MenuAction?]) onClose;
  final VoidCallback? onLeft;
  final VoidCallback? onRight;

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        Positioned(
          left: barrierInsets.left,
          top: barrierInsets.top,
          right: barrierInsets.right,
          bottom: barrierInsets.bottom,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: (_) => onClose(),
            onSecondaryTapDown: (_) => onClose(),
            // Not quite invisible: Klara gives clicks on fully transparent
            // pixels to the client window below.
            child: const ColoredBox(color: Color(0x01000000)),
          ),
        ),
        Positioned.fill(
          child: CustomSingleChildLayout(
            delegate: _MenuLayoutDelegate(anchor: anchor, above: above, align: align, below: child != null),
            child: TweenAnimationBuilder<double>(
              tween: Tween(begin: 0, end: 1),
              duration: KlaraTokens.fast,
              curve: Curves.easeOutCubic,
              builder: (context, t, child) => Opacity(
                opacity: t,
                child: Transform.translate(offset: Offset(0, (1 - t) * (above ? 4 : -4)), child: child),
              ),
              child: child ?? GlassMenuPanel(
                items: items,
                onSelected: onClose,
                onDismiss: onClose,
                onLeft: onLeft,
                onRight: onRight,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _MenuLayoutDelegate extends SingleChildLayoutDelegate {
  _MenuLayoutDelegate({required this.anchor, required this.above, required this.align, this.below = false});

  /// Stays under the anchor and scrolls instead of moving up.
  final bool below;
  final Offset anchor;
  final bool above;
  final GlassMenuAlign align;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      below ? BoxConstraints(maxWidth: constraints.maxWidth, maxHeight: math.max(0, constraints.maxHeight - anchor.dy - 8)) : constraints.loosen();

  @override
  Offset getPositionForChild(Size size, Size child) {
    var x = switch (align) {
      GlassMenuAlign.start => anchor.dx,
      GlassMenuAlign.center => anchor.dx - child.width / 2,
      GlassMenuAlign.end => anchor.dx - child.width,
    };
    var y = above ? anchor.dy - child.height : anchor.dy;
    x = x.clamp(6.0, math.max(6.0, size.width - child.width - 6));
    y = y.clamp(0.0, math.max(0.0, size.height - child.height));
    return Offset(x, y);
  }

  @override
  bool shouldRelayout(_MenuLayoutDelegate old) =>
      old.anchor != anchor || old.above != above || old.align != align;
}
