import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:klara_core/klara_core.dart';
import 'package:klara_ui/klara_ui.dart';

import 'expose_layout.dart';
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

  /// Whether a client body may show the real client right now (no
  /// transform, fully shown, settled): see `ClientSurface`.
  final ValueNotifier<bool> live = ValueNotifier(false);
  _Phase phase = _Phase.normal;

  /// An animation waits for the content of the client to be painted; until
  /// then the window stays as it is.
  bool waiting = false;
  Rect? waitingRect;

  /// Of a client window; kept while it fades out after the client is gone.
  Widget? body;
  bool ownTitleBar = false;

  /// Dock tile rect captured when a restore starts: the thumbnail leaves the
  /// Dock immediately, but the window must still grow out of where it was.
  Rect? frozenTarget;

  Rect get rect => waitingRect ?? _rect;
  Rect get _rect => geometry.isAnimating ? Rect.lerp(fromRect, window.rect, geometry.value)! : window.rect;

  void dispose() {
    appear.dispose();
    genie.dispose();
    geometry.dispose();
    live.dispose();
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
/// * any other rect change (drag, resize) → follows 1:1;
/// * current Space change → all windows slide sideways together;
/// * Exposé / Mission Control → windows spring into a non-overlapping
///   grid (scaled, not re-laid out) and back.
class WindowLayer extends StatefulWidget {
  const WindowLayer({
    super.key,
    required this.shell,
    this.contents = const {},
    this.exposeInsets = _defaultInsets,
    this.clientBody,
    this.prepareContent,
    this.revealTitle = false,
  });

  final ShellController shell;

  /// Bodies of in-process apps (Finder), by app id.
  final Map<String, WindowContentBuilder> contents;

  /// Area left free around the Exposé grid; `missionControl` is true when
  /// the Spaces bar is shown on top.
  final EdgeInsets Function(bool missionControl) exposeInsets;

  /// Body of a window that shows a Wayland client (below the standard title
  /// bar), or null for other windows. [live] says when the client itself may
  /// be shown instead of its picture.
  final Widget? Function(ShellWindow window, ValueListenable<bool> live)? clientBody;

  /// Called before an animation of these windows; the animation starts when
  /// the content of the clients among them can be painted. Null = at once.
  final Future<void>? Function(Iterable<int> windowIds)? prepareContent;

  /// Show the title bar of a client in fullscreen.
  final bool revealTitle;

  static EdgeInsets _defaultInsets(bool missionControl) => const EdgeInsets.all(48);

  @override
  State<WindowLayer> createState() => _WindowLayerState();
}

class _WindowLayerState extends State<WindowLayer> with TickerProviderStateMixin {
  final Map<int, _Tracked> _tracked = {};

  /// Paint order: shell order, with closing ghosts kept where they were.
  List<int> _order = [];

  ShellAnchors? _anchors;

  /// Current Space as a continuous value (springs between integers).
  late final AnimationController _space =
      AnimationController.unbounded(vsync: this, value: widget.shell.currentSpace.toDouble());

  /// 0 = normal, 1 = spread out by Exposé.
  late final AnimationController _expose = AnimationController.unbounded(vsync: this);

  /// Windows taking part in the current (or just dismissed) Exposé.
  Set<int> _exposeIds = const {};
  bool _missionControl = false;
  int? _exposeHover;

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
    _space.dispose();
    _expose.dispose();
    super.dispose();
  }

  /// Runs [start], an animation of [windowIds], as soon as they can be
  /// painted.
  void _whenReady(Iterable<int> windowIds, VoidCallback start) {
    final ready = widget.prepareContent?.call(windowIds);
    if (ready == null) return start();
    ready.whenComplete(() {
      if (mounted) start();
    });
  }

  /// Takes the pictures for the Dock and the Spaces bar after the next frame.
  void _takePictures(Iterable<int> windowIds) {
    final ids = windowIds.toList();
    if (_anchors == null || ids.isEmpty) return;
    WidgetsBinding.instance
      ..addPostFrameCallback((_) async {
        for (final id in ids) {
          final t = _tracked[id];
          final image = t == null || !mounted ? null : await _capture(t, small: true);
          if (image == null) continue;
          mounted && _tracked.containsKey(id) ? _anchors!.pictures.put(id, image) : image.dispose();
        }
      })
      ..scheduleFrame();
  }

  Iterable<int> _windowsOf(int space) => [
        for (final w in widget.shell.windows)
          if (w.space == space && !w.minimized) w.id,
      ];

  void _syncSpacesAndExpose() {
    final shell = widget.shell;
    final space = shell.currentSpace.toDouble();
    if (_spaceTarget != space) {
      final from = _spaceTarget.round();
      _spaceTarget = space;
      _whenReady([..._windowsOf(from), ..._windowsOf(space.round())], () {
        if (_spaceTarget != space) return;
        KlaraMotion.springTo(_space, space, spring: _spaceSpring);
        _takePictures(_windowsOf(from));
      });
    }
    if (shell.exposeActive) {
      final app = shell.exposedAppId;
      _missionControl = app == null;
      _exposeIds = {
        for (final w in shell.windows)
          if (w.space == shell.currentSpace && !w.minimized && (app == null || w.appId == app)) w.id,
      };
      if (_exposeTarget != 1) {
        _exposeTarget = 1;
        _whenReady(_exposeIds, () {
          if (_exposeTarget != 1) return;
          KlaraMotion.springTo(_expose, 1, spring: _exposeSpring);
          if (_missionControl) _takePictures(_exposeIds);
        });
      }
    } else if (_exposeTarget != 0) {
      _exposeTarget = 0;
      _exposeHover = null;
      KlaraMotion.springTo(_expose, 0, spring: _exposeSpring).whenCompleteOrCancel(() {
        if (mounted && !widget.shell.exposeActive && _expose.value.abs() < 0.01) {
          setState(() => _exposeIds = const {});
        }
      });
    }
  }

  late double _spaceTarget = widget.shell.currentSpace.toDouble();
  double _exposeTarget = 0;
  static final _spaceSpring = SpringDescription.withDampingRatio(mass: 1, stiffness: 260, ratio: 0.92);
  static final _exposeSpring = SpringDescription.withDampingRatio(mass: 1, stiffness: 300, ratio: 0.82);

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
          _whenReady([w.id], () {
            if (_tracked[w.id] == n && n.phase != _Phase.closing) KlaraMotion.springTo(n.appear, 1);
          });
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
        t.waitingRect = t.fromRect;
        _whenReady([w.id], () {
          if (_tracked[w.id] != t || t.waitingRect == null) return;
          t.waitingRect = null;
          t.geometry.value = 0;
          KlaraMotion.springTo(t.geometry, 1);
        });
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
    _syncSpacesAndExpose();
    if (!initial && mounted) setState(() {});
  }

  void _startClose(int id, _Tracked t) {
    t.phase = _Phase.closing;
    t.waiting = true;
    _whenReady([id], () {
      if (_tracked[id] != t) return;
      setState(() => t.waiting = false);
      t.appear
          .animateBack(0, duration: KlaraMotion.close, curve: Curves.easeInCubic)
          .whenCompleteOrCancel(() {
        if (!mounted) return;
        setState(() {
          _tracked.remove(id)?.dispose();
          _order.remove(id);
        });
        _anchors?.pictures.remove(id);
      });
    });
  }

  void _startMinimize(_Tracked t) {
    t.phase = _Phase.capturing;
    _anchors?.setInFlight('win:${t.window.id}', true);
    t.waiting = true;
    _whenReady([t.window.id], () {
      t.waiting = false;
      if (t.phase != _Phase.capturing) return;
      // Let the window paint one more frame, then snapshot it.
      setState(() => _snapshot(t));
    });
  }

  void _snapshot(_Tracked t) {
    _takePictures([t.window.id]);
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

  Future<ui.Image?> _capture(_Tracked t, {bool small = false}) async {
    final ro = t.boundary.currentContext?.findRenderObject();
    if (ro is! RenderRepaintBoundary || !ro.hasSize) return null;
    try {
      final dpr = View.of(context).devicePixelRatio;
      return await ro.toImage(pixelRatio: small ? dpr * math.min(1, 320 / math.max(1, ro.size.width)) : dpr);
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

  /// Exposé slots for the participating windows, in local coordinates.
  Map<int, Rect> _exposeTargets(Size size) {
    if (_exposeIds.isEmpty) return const {};
    final ids = [
      for (final id in _order)
        if (_exposeIds.contains(id) && _tracked[id] != null && _tracked[id]!.phase == _Phase.normal) id,
    ];
    final area = widget.exposeInsets(_missionControl).deflateRect(Offset.zero & size);
    final slots = exposeLayout([for (final id in ids) _tracked[id]!.window.rect], area);
    return {for (var i = 0; i < ids.length; i++) ids[i]: slots[i]};
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      final size = constraints.biggest;
      return AnimatedBuilder(
        animation: Listenable.merge([_space, _expose]),
        builder: (context, _) => _buildLayer(context, size),
      );
    });
  }

  Widget _buildLayer(BuildContext context, Size size) {
    final shell = widget.shell;
    final focusedId = shell.focusedWindow?.id;
    final space = _space.value;
    final e = _expose.value;
    final exposing = e > 0.001 && _exposeIds.isNotEmpty;
    final targets = exposing ? _exposeTargets(size) : const <int, Rect>{};
    final interactive = shell.exposeActive;

    final children = <Widget>[];

    // Mission Control / Exposé backdrop: dims and blurs the desktop; a
    // click on it dismisses.
    if (exposing) {
      final k = e.clamp(0.0, 1.0);
      children.add(Positioned.fill(
        key: const ValueKey('expose-scrim'),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: interactive ? shell.dismissExpose : null,
          child: ClipRect(
            child: BackdropFilter(
              filter: ui.ImageFilter.blur(sigmaX: 14 * k, sigmaY: 14 * k),
              child: ColoredBox(color: const Color(0xFF000000).withValues(alpha: 0.28 * k)),
            ),
          ),
        ),
      ));
    }

    for (final id in _order) {
      final t = _tracked[id];
      if (t == null) continue;
      // Windows of other Spaces exist only while sliding past.
      final dx = (t.window.space - space) * size.width;
      if (dx.abs() >= size.width) continue;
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
          final focused = id == focusedId;
          final slot = targets[id];
          final dimOut = exposing && slot == null ? (1 - e).clamp(0.0, 1.0) : 1.0;
          final content = widget.contents[t.window.appId];
          if (t.phase != _Phase.closing) {
            t.body = widget.clientBody?.call(t.window, t.live);
            t.ownTitleBar = shell.hasOwnTitleBar(id);
          }
          children.add(AnimatedBuilder(
            key: ValueKey(id),
            animation: Listenable.merge([t.appear, t.geometry]),
            builder: (context, child) {
              final a = t.appear.value.clamp(0.0, 1.0);
              final r = t.rect;
              t.live.value = (t.phase == _Phase.normal || t.waiting) &&
                  a >= 0.999 &&
                  !t.geometry.isAnimating &&
                  !exposing &&
                  dx == 0 &&
                  dimOut >= 1;
              // Exactly 1 when settled: an identity transform adds no layer,
              // so a client body lines up pixel-exactly with its client.
              Widget w = Transform.scale(scale: a >= 0.999 ? 1.0 : 0.94 + 0.06 * a, child: child);
              if (slot != null && r.width > 0) {
                // Exposé: move and scale the finished window as a picture;
                // its client is not asked to re-layout.
                final l = Rect.lerp(r, slot, e)!;
                final k = l.width / r.width;
                w = Transform(
                  transform: Matrix4.translationValues(l.left - r.left, l.top - r.top, 0)
                    ..multiply(Matrix4.diagonal3Values(k, k, 1)),
                  child: w,
                );
              }
              // At rest on whole pixels, as the compositor places clients.
              final at = t.live.value
                  ? Rect.fromLTRB(r.left.roundToDouble(), r.top.roundToDouble(), r.right.roundToDouble(), r.bottom.roundToDouble())
                  : r.shift(Offset(dx, 0));
              return Positioned.fromRect(
                rect: at,
                child: IgnorePointer(
                  ignoring: t.phase != _Phase.normal || exposing,
                  child: Opacity(opacity: (a * dimOut).clamp(0.0, 1.0), child: w),
                ),
              );
            },
            child: RepaintBoundary(
              key: t.boundary,
              child: GlassLevel(
                windowId: id,
                child: SimWindow(
                  window: t.window,
                  app: shell.appById(t.window.appId),
                  focused: focused,
                  shell: shell,
                  content: content,
                  body: t.body,
                  ownTitleBar: t.ownTitleBar,
                  revealTitle: widget.revealTitle,
                ),
              ),
            ),
          ));
      }
    }

    // Exposé hit targets: hover highlight + title, click to pick, drag
    // onto a Space in Mission Control.
    if (exposing) {
      for (final entry in targets.entries) {
        final t = _tracked[entry.key]!;
        final r = Rect.lerp(t.rect, entry.value, e)!;
        children.add(Positioned.fromRect(
          key: ValueKey('expose:${entry.key}'),
          rect: r,
          child: _ExposeTile(
            window: t.window,
            interactive: interactive,
            hovered: _exposeHover == entry.key,
            progress: e.clamp(0.0, 1.0),
            onHover: (h) => setState(() => _exposeHover = h ? entry.key : (_exposeHover == entry.key ? null : _exposeHover)),
            onPick: () => shell.focusWindow(entry.key),
          ),
        ));
      }
    }
    return Stack(clipBehavior: Clip.none, children: children);
  }
}

/// Invisible box over a window in Exposé: highlight ring and title on
/// hover, click to choose, draggable onto a Space thumbnail.
class _ExposeTile extends StatelessWidget {
  const _ExposeTile({
    required this.window,
    required this.interactive,
    required this.hovered,
    required this.progress,
    required this.onHover,
    required this.onPick,
  });

  final ShellWindow window;
  final bool interactive;
  final bool hovered;
  final double progress;
  final ValueChanged<bool> onHover;
  final VoidCallback onPick;

  @override
  Widget build(BuildContext context) {
    final ring = Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: hovered ? KlaraTokens.accent : const Color(0x00000000),
          width: 3,
        ),
      ),
    );
    final title = Positioned(
      left: -40,
      right: -40,
      bottom: -34,
      child: Center(
        child: AnimatedOpacity(
          opacity: hovered ? 1 : 0,
          duration: KlaraTokens.fast,
          child: GlassSurface(
            borderRadius: BorderRadius.circular(9),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            child: Text(
              window.title,
              overflow: TextOverflow.ellipsis,
              style: KlaraTokens.text.copyWith(fontSize: 12.5, fontWeight: FontWeight.w600),
            ),
          ),
        ),
      ),
    );
    final body = Stack(clipBehavior: Clip.none, children: [Positioned.fill(child: ring), title]);
    if (!interactive) return IgnorePointer(child: body);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => onHover(true),
      onExit: (_) => onHover(false),
      child: Draggable<int>(
        data: window.id,
        dragAnchorStrategy: pointerDragAnchorStrategy,
        feedback: Opacity(
          opacity: 0.85,
          child: GlassSurface(
            borderRadius: BorderRadius.circular(10),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Text(window.title, style: KlaraTokens.text.copyWith(fontWeight: FontWeight.w600)),
          ),
        ),
        child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: onPick, child: body),
      ),
    );
  }
}
