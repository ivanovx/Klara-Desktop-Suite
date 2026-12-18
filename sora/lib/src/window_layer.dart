import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:klara_core/klara_core.dart';
import 'package:klara_ui/klara_ui.dart';

import 'genie.dart';
import 'sim_window.dart';

enum _Phase { normal, capturing, minimizing, minimized, restoring, closing }

/// Per-window animation state.
class _Tracked {
  _Tracked(this.window, TickerProvider vsync)
      : appear = AnimationController(vsync: vsync),
        genie = AnimationController(vsync: vsync, duration: KlaraMotion.genie),
        geometry = AnimationController.unbounded(vsync: vsync, value: 1);

  ShellWindow window;
  final GlobalKey boundary = GlobalKey();

  /// 0 = invisible, 1 = shown (open / close).
  final AnimationController appear;

  /// 0 = on screen, 1 = inside its Dock tile.
  final AnimationController genie;

  /// 0 → [fromRect], 1 → window.rect (spring, may overshoot).
  final AnimationController geometry;
  Rect fromRect = Rect.zero;

  ui.Image? snapshot;
  _Phase phase = _Phase.normal;

  /// Dock tile rect captured when a restore starts: the thumbnail leaves the
  /// Dock immediately, but the window must still grow out of where it was.
  Rect? frozenTarget;

  Rect get rect => geometry.isAnimating ? Rect.lerp(fromRect, window.rect, geometry.value)! : window.rect;

  void dispose() {
    appear.dispose();
    genie.dispose();
    geometry.dispose();
    snapshot?.dispose();
  }
}

/// All app windows, with their transitions.
///
/// Works purely by diffing [ShellController.windows] between updates:
/// * new window → spring in (scale + fade);
/// * removed window → quick fade/shrink of a ghost;
/// * minimized false→true → snapshot, then Genie into the Dock tile;
/// * minimized true→false → reverse Genie out of the tile;
/// * zoom / fullscreen change → spring between the old and new rect;
/// * any other rect change (drag, resize) → follows 1:1.
class WindowLayer extends StatefulWidget {
  const WindowLayer({super.key, required this.shell});

  final ShellController shell;

  @override
  State<WindowLayer> createState() => _WindowLayerState();
}

class _WindowLayerState extends State<WindowLayer> with TickerProviderStateMixin {
  final Map<int, _Tracked> _tracked = {};

  /// Paint order: shell order, with closing ghosts kept where they were.
  List<int> _order = [];

  ShellAnchors? _anchors;

  @override
  void initState() {
    super.initState();
    widget.shell.addListener(_sync);
    _sync(initial: true);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _anchors = ShellAnchorsScope.maybeOf(context);
  }

  @override
  void didUpdateWidget(WindowLayer old) {
    super.didUpdateWidget(old);
    if (old.shell != widget.shell) {
      old.shell.removeListener(_sync);
      widget.shell.addListener(_sync);
    }
  }

  @override
  void dispose() {
    widget.shell.removeListener(_sync);
    for (final t in _tracked.values) {
      t.dispose();
    }
    super.dispose();
  }

  void _sync({bool initial = false}) {
    final current = widget.shell.windows;
    final ids = {for (final w in current) w.id};

    for (final w in current) {
      final t = _tracked[w.id];
      if (t == null) {
        final n = _Tracked(w, this);
        _tracked[w.id] = n;
        if (w.minimized) {
          n.phase = _Phase.minimized;
        } else if (initial) {
          n.appear.value = 1;
        } else {
          n.appear.value = 0;
          KlaraMotion.springTo(n.appear, 1);
        }
        continue;
      }
      final old = t.window;
      if (t.phase == _Phase.closing) {
        // Reappeared with the same id (unlikely) – treat as new.
        t.phase = _Phase.normal;
        KlaraMotion.springTo(t.appear, 1);
      }
      if (!old.minimized && w.minimized) {
        _startMinimize(t);
      } else if (old.minimized && !w.minimized) {
        _startRestore(t);
      }
      if (old.modeDiffers(w) && old.rect != w.rect) {
        t.fromRect = t.rect; // current on-screen rect, even mid-animation
        t.geometry.value = 0;
        KlaraMotion.springTo(t.geometry, 1);
      } else if (old.rect != w.rect && t.geometry.isAnimating) {
        t.geometry.stop();
        t.geometry.value = 1;
      }
      t.window = w;
    }

    for (final entry in _tracked.entries.toList()) {
      final t = entry.value;
      if (!ids.contains(entry.key) && t.phase != _Phase.closing) {
        _startClose(entry.key, t);
      }
    }

    // New order: shell order, then splice ghosts back at their old index.
    final next = [for (final w in current) w.id];
    for (var i = 0; i < _order.length; i++) {
      final id = _order[i];
      if (!ids.contains(id) && _tracked.containsKey(id)) {
        next.insert(i.clamp(0, next.length), id);
      }
    }
    _order = next;
    if (!initial && mounted) setState(() {});
  }

  void _startClose(int id, _Tracked t) {
    t.phase = _Phase.closing;
    t.appear
        .animateBack(0, duration: KlaraMotion.close, curve: Curves.easeInCubic)
        .whenCompleteOrCancel(() {
      if (!mounted) return;
      setState(() {
        _tracked.remove(id)?.dispose();
        _order.remove(id);
      });
    });
  }

  void _startMinimize(_Tracked t) {
    t.phase = _Phase.capturing;
    _anchors?.setInFlight('win:${t.window.id}', true);
    // Let the window paint one more frame, then snapshot it.
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final image = await _capture(t);
      if (!mounted || t.phase != _Phase.capturing) {
        image?.dispose();
        return;
      }
      t.snapshot?.dispose();
      t.snapshot = image;
      if (image == null) {
        _finishMinimize(t);
        return;
      }
      setState(() => t.phase = _Phase.minimizing);
      t.genie.duration = KlaraMotion.genie;
      t.genie.forward(from: 0).whenCompleteOrCancel(() => _finishMinimize(t));
    });
  }

  void _finishMinimize(_Tracked t) {
    _anchors?.setInFlight('win:${t.window.id}', false);
    if (!mounted || !t.window.minimized) return;
    setState(() => t.phase = _Phase.minimized);
  }

  void _startRestore(_Tracked t) {
    if (t.snapshot == null) {
      t.phase = _Phase.normal;
      t.appear.value = 0;
      KlaraMotion.springTo(t.appear, 1);
      return;
    }
    t.phase = _Phase.restoring;
    t.frozenTarget = _anchors?['win:${t.window.id}'];
    _anchors?.setInFlight('win:${t.window.id}', true);
    t.genie.reverse(from: 1).whenCompleteOrCancel(() {
      _anchors?.setInFlight('win:${t.window.id}', false);
      if (!mounted || t.window.minimized) return;
      setState(() => t.phase = _Phase.normal);
    });
  }

  Future<ui.Image?> _capture(_Tracked t) async {
    final ro = t.boundary.currentContext?.findRenderObject();
    if (ro is! RenderRepaintBoundary || !ro.hasSize) return null;
    try {
      final dpr = View.of(context).devicePixelRatio;
      return await ro.toImage(pixelRatio: dpr);
    } catch (_) {
      return null;
    }
  }

  /// Where a window should fly to/from: its own thumbnail tile, else its
  /// app's icon, else the bottom centre of the screen.
  Rect _target(_Tracked t, Size size) {
    final a = _anchors;
    final frozen = t.phase == _Phase.restoring ? t.frozenTarget : null;
    final global = frozen ?? a?['win:${t.window.id}'] ?? a?['app:${t.window.appId}'];
    if (global != null) {
      final box = context.findRenderObject() as RenderBox?;
      if (box != null && box.hasSize) return global.shift(-box.localToGlobal(Offset.zero));
      return global;
    }
    return Rect.fromCenter(center: Offset(size.width / 2, size.height - 40), width: 48, height: 48);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      final size = constraints.biggest;
      final shell = widget.shell;
      final visible = shell.windows.where((w) => !w.minimized).toList();
      final topId = visible.isEmpty ? null : visible.last.id;

      final children = <Widget>[];
      for (final id in _order) {
        final t = _tracked[id];
        if (t == null) continue;
        switch (t.phase) {
          case _Phase.minimized:
            continue;
          case _Phase.minimizing:
          case _Phase.restoring:
            final image = t.snapshot!;
            final from = t.window.rect;
            children.add(Positioned.fill(
              key: ValueKey('genie:$id'),
              child: IgnorePointer(
                child: CustomPaint(
                  painter: GeniePainter(
                    image: image,
                    from: from,
                    to: () => _target(t, size),
                    progress: t.genie,
                  ),
                ),
              ),
            ));
          case _Phase.normal:
          case _Phase.capturing:
          case _Phase.closing:
            final focused = id == topId && shell.focusedAppId == t.window.appId;
            children.add(AnimatedBuilder(
              key: ValueKey(id),
              animation: Listenable.merge([t.appear, t.geometry]),
              builder: (context, child) {
                final a = t.appear.value.clamp(0.0, 1.0);
                return Positioned.fromRect(
                  rect: t.rect,
                  child: IgnorePointer(
                    ignoring: t.phase != _Phase.normal,
                    child: Opacity(
                      opacity: a,
                      child: Transform.scale(scale: 0.94 + 0.06 * a, child: child),
                    ),
                  ),
                );
              },
              child: RepaintBoundary(
                key: t.boundary,
                child: SimWindow(
                  window: t.window,
                  app: shell.appById(t.window.appId),
                  focused: focused,
                  shell: shell,
                ),
              ),
            ));
        }
      }
      return Stack(clipBehavior: Clip.none, children: children);
    });
  }
}
