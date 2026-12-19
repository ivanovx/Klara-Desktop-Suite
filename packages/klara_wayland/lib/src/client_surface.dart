import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import 'client_pictures.dart';
import 'wayland_shell.dart';

/// A blurred panel on screen, and the window it belongs to (null: it lies
/// above all windows).
typedef GlassOnScreen = ({Rect rect, int? windowId});

/// Decides for every client on screen who shows it, and tells the compositor.
///
/// A settled window is a hole in Sora's frame: the compositor shows the
/// client below, at no cost. Sora paints the client's picture instead while
/// * the window moves through an animation or is scaled (not `live`);
/// * glass lies over it, which needs something to blur;
/// and, inside a hole, where the rounded corners of another client's window
/// above leave it uncovered: the compositor has only square windows.
///
/// After every frame the result goes out through [onLayout] if it changed. A
/// client neither shown nor drawn is hidden by the compositor.
class ClientLayout {
  ClientLayout({required this.onLayout, required this.order, required this.pictures, this.framesAbove, this.rankOfWindow, this.takesPointer}) {
    SchedulerBinding.instance.addPersistentFrameCallback(_afterFrame);
  }

  /// Receives the arguments of the `layout` call (see `klara/src/shell.cc`).
  final void Function(Map<String, Object?> layout) onLayout;

  /// Stacking rank of a client id (higher is on top).
  final int Function(int clientId) order;

  final ClientPictures pictures;

  /// Outer rects of all windows above a client, the shell's own too.
  final List<Rect> Function(int clientId)? framesAbove;

  /// Rank, as in [order], of a shell window.
  final int Function(int windowId)? rankOfWindow;

  /// False while the shell has something open that takes all clicks.
  final bool Function()? takesPointer;

  /// The glass on screen; set by the shell that draws it.
  Iterable<GlassOnScreen> Function()? glass;

  /// Corner radius of the windows.
  static const double cornerRadius = 16;

  final Map<int, RenderClientSurface> _surfaces = {};
  bool _disposed = false;

  int _serial = 0;
  String _sent = '';
  List<Map<String, Object?>> _windows = const [];

  /// Clients whose picture is wanted: true = a few times a second will do.
  Map<int, bool> _draw = {};

  /// From which layout on a picture of the client is recent enough.
  final Map<int, int> _asked = {};

  /// Clients an animation is about to need.
  final Map<int, Timer> _held = {};
  final Set<int> _gone = {};

  void _register(int id, RenderClientSurface ro) => _surfaces[id] = ro;
  void _unregister(int id, RenderClientSurface ro) {
    if (_surfaces[id] == ro) {
      _surfaces.remove(id);
      if (_gone.remove(id)) pictures.remove(id);
    }
    SchedulerBinding.instance.scheduleFrame();
  }

  /// A new client: its first picture comes without asking.
  void clientMapped(int id) {
    _gone.remove(id);
    _draw = {..._draw, id: false};
    _asked[id] = 0;
  }

  /// The client is gone. Its last picture stays while its window fades out;
  /// false if there is no such window on screen.
  bool clientUnmapped(int id) {
    _draw = {..._draw}..remove(id);
    _asked.remove(id);
    _held.remove(id)?.cancel();
    if (_surfaces.containsKey(id)) return _gone.add(id);
    pictures.remove(id);
    return false;
  }

  /// Done when the current content of [ids] can be painted, so that an
  /// animation starts with it. Gives up after a moment: a window without its
  /// content is better than one that does not move.
  Future<void> prepare(Iterable<int> ids) {
    final waits = <Future<void>>[];
    for (final id in ids) {
      if (_gone.contains(id)) {
        waits.add(pictures.of(id).arrived);
        continue;
      }
      _held.remove(id)?.cancel();
      _held[id] = Timer(const Duration(seconds: 1), () {
        _held.remove(id);
        SchedulerBinding.instance.scheduleFrame();
      });
    }
    _send(_windows, {..._draw, for (final id in _held.keys) id: false});
    for (final id in ids) {
      if (!_gone.contains(id)) waits.add(pictures.of(id).reach(_asked[id] ?? 0));
    }
    return Future.wait(waits).timeout(const Duration(milliseconds: 250), onTimeout: () => const []);
  }

  /// Rect of a client on screen, or null while the compositor cannot show it
  /// at that place.
  static Rect? placementOf(RenderClientSurface ro) {
    if (!ro.attached || !ro.hasSize || !ro.live) return null;
    final m = ro.getTransformTo(null);
    final r = MatrixUtils.transformRect(m, Offset.zero & ro.size);
    // Only a plain translation can be mirrored by the compositor.
    if ((r.width - ro.size.width).abs() > 0.5 || (r.height - ro.size.height).abs() > 0.5) return null;
    return r;
  }

  void _afterFrame(Duration _) {
    if (_disposed) return;
    final ids = _surfaces.keys.toList()..sort((a, b) => order(a).compareTo(order(b)));
    final placed = <int, Rect>{};
    final draw = <int, bool>{for (final id in _held.keys) id: false};
    for (final id in ids) {
      final ro = _surfaces[id]!;
      final r = placementOf(ro);
      if (r != null) {
        placed[id] = r;
      } else if (!_gone.contains(id)) {
        // Made smaller (Exposé) it is one of many, and each change means a
        // new frame of all of them: after the first a few a second will do.
        draw[id] = !ro.live && ro._isScaled && pictures.of(id).serial >= (_asked[id] ?? 0);
        _held.remove(id)?.cancel(); // the animation has it now
      }
    }
    final panels = placed.isEmpty ? const <GlassOnScreen>[] : [...?glass?.call()];
    final windows = <Map<String, Object?>>[];
    for (final MapEntry(key: id, value: r) in placed.entries) {
      final ro = _surfaces[id]!;
      final rank = order(id);
      final over = [
        for (final g in panels)
          if (g.rect.overlaps(r) && (g.windowId == null || (rankOfWindow?.call(g.windowId!) ?? 0) > rank)) g.rect,
      ];
      final corners = over.isEmpty ? _cornersAbove(id, r, placed) : const <Rect>[];
      if (over.isNotEmpty) {
        draw[id] = false;
      } else if (corners.isNotEmpty) {
        draw.putIfAbsent(id, () => true);
      }
      // The hole stays until there is a picture to put in its place.
      final ready = draw[id] == false && _draw[id] == false && pictures.of(id).serial >= (_asked[id] ?? 0);
      ro._setDrawn(over.isNotEmpty && (ro._drawn || ready), corners);
      if (!draw.containsKey(id) && !_gone.contains(id)) pictures.of(id).clear();
      windows.add({
        'id': id,
        'x': r.left.round(),
        'y': r.top.round(),
        'w': r.width.round(),
        'h': r.height.round(),
        if (over.isNotEmpty)
          'open': [
            if (takesPointer?.call() ?? true)
              for (final o in _uncovered(r, [...over, ...?framesAbove?.call(id)])) ...[
                o.left.round(),
                o.top.round(),
                o.right.round() - o.left.round(),
                o.bottom.round() - o.top.round(),
              ],
          ],
      });
    }
    _send(windows, draw);
  }

  /// Where [r] shows behind the corners of client windows above it.
  List<Rect> _cornersAbove(int id, Rect r, Map<int, Rect> placed) {
    final out = <Rect>[];
    var above = false;
    for (final MapEntry(key: other, value: o) in placed.entries) {
      if (other == id) {
        above = true;
        continue;
      }
      if (!above || !o.overlaps(r) || !_surfaces[other]!.rounded) continue;
      const c = cornerRadius + 1;
      for (final corner in [
        Rect.fromLTWH(o.left, o.top, c, c),
        Rect.fromLTWH(o.right - c, o.top, c, c),
        Rect.fromLTWH(o.left, o.bottom - c, c, c),
        Rect.fromLTWH(o.right - c, o.bottom - c, c, c),
      ]) {
        if (corner.overlaps(r)) out.add(corner.intersect(r).shift(-r.topLeft));
      }
    }
    return out;
  }

  /// [r] without [covers], as boxes that do not overlap.
  static List<Rect> _uncovered(Rect r, List<Rect> covers) {
    var parts = [r];
    for (final c in covers) {
      parts = [
        for (final p in parts)
          if (!c.overlaps(p))
            p
          else ...[
            if (c.top > p.top) Rect.fromLTRB(p.left, p.top, p.right, c.top),
            if (c.bottom < p.bottom) Rect.fromLTRB(p.left, c.bottom, p.right, p.bottom),
            if (c.left > p.left) Rect.fromLTRB(p.left, p.top > c.top ? p.top : c.top, c.left, p.bottom < c.bottom ? p.bottom : c.bottom),
            if (c.right < p.right) Rect.fromLTRB(c.right, p.top > c.top ? p.top : c.top, p.right, p.bottom < c.bottom ? p.bottom : c.bottom),
          ],
      ];
    }
    return parts;
  }

  void _send(List<Map<String, Object?>> windows, Map<int, bool> draw) {
    final key = '$windows$draw${_held.keys}';
    if (key == _sent) return;
    _sent = key;
    _serial++;
    for (final MapEntry(key: id, value: slow) in draw.entries) {
      final before = _draw[id];
      if (before == null || (before && !slow)) _asked[id] = _serial;
    }
    _windows = windows;
    _draw = draw;
    onLayout({
      'serial': _serial,
      'windows': windows,
      'draw': [
        for (final MapEntry(key: id, value: slow) in draw.entries) {'id': id, 'slow': slow, if (_held.containsKey(id)) 'hold': true},
      ],
    });
  }

  /// Forget what was sent, so the next frame reports again (after the
  /// compositor restarted its view of the clients).
  void invalidate() {
    _sent = '';
    SchedulerBinding.instance.scheduleFrame();
  }

  void dispose() {
    _disposed = true;
    for (final t in _held.values) {
      t.cancel();
    }
    _held.clear();
  }
}

/// The area of a Wayland client.
///
/// While [live] (the window is settled, nothing transforms it) it paints
/// fully transparent pixels, a "hole": the compositor puts the client's
/// surface below Sora at the same place and sends pointer input over
/// transparent pixels to the client. Otherwise it paints the client's
/// picture. [ClientLayout] has the details.
class ClientSurface extends LeafRenderObjectWidget {
  const ClientSurface({
    super.key,
    required this.clientId,
    required this.layout,
    required this.live,
    this.rounded = true,
    this.placeholder = const Color(0xFFF2F2F5),
  });

  final int clientId;
  final ClientLayout layout;
  final ValueListenable<bool> live;

  /// The window has round corners (not in fullscreen).
  final bool rounded;

  /// Until the first picture is there.
  final Color placeholder;

  @override
  RenderClientSurface createRenderObject(BuildContext context) =>
      RenderClientSurface(clientId: clientId, layout: layout, live: live, placeholder: placeholder)..rounded = rounded;

  @override
  void updateRenderObject(BuildContext context, RenderClientSurface ro) {
    ro
      ..clientId = clientId
      ..clientLayout = layout
      ..liveListenable = live
      ..rounded = rounded
      ..placeholder = placeholder;
  }
}

/// Moves or resizes [windowId] when the client hands over a drag of its own
/// title bar or edge. The compositor gives the pointer to the shell only
/// then, so a drag that begins on the client is always such a one.
class ClientDragArea extends StatefulWidget {
  const ClientDragArea({super.key, required this.shell, required this.windowId, required this.child});

  final WaylandShell shell;
  final int windowId;
  final Widget child;

  @override
  State<ClientDragArea> createState() => _ClientDragAreaState();
}

class _ClientDragAreaState extends State<ClientDragArea> {
  Offset _from = Offset.zero, _last = Offset.zero;
  Rect? _rect;

  void _move(PointerMoveEvent e) {
    final shell = widget.shell, id = widget.windowId;
    final side = shell.clientDrag(shell.clientIdOf(id) ?? -1);
    final start = _rect;
    if (side == null || start == null) return;
    if (side == Alignment.center) {
      shell.moveWindow(id, e.position - _last);
      _last = e.position;
    } else {
      shell.resizeWindow(id, shell.sizeLimits(id).resize(start, side, e.position - _from, top: shell.workArea.top));
    }
  }

  void _end() {
    _rect = null;
    widget.shell.endClientDrag(widget.shell.clientIdOf(widget.windowId) ?? -1);
  }

  @override
  Widget build(BuildContext context) => Listener(
        onPointerDown: (e) {
          _from = _last = e.position;
          _rect = widget.shell.windowById(widget.windowId)?.rect;
        },
        onPointerMove: _move,
        onPointerUp: (_) => _end(),
        onPointerCancel: (_) => _end(),
        child: widget.child,
      );
}

class RenderClientSurface extends RenderBox {
  RenderClientSurface({
    required int clientId,
    required ClientLayout layout,
    required ValueListenable<bool> live,
    required Color placeholder,
  })  : _clientId = clientId,
        _layout = layout,
        _live = live,
        _placeholder = placeholder;

  int _clientId;
  ClientLayout _layout;
  ValueListenable<bool> _live;
  Color _placeholder;
  bool rounded = true;

  /// Live, but painted here: there is glass above.
  bool _drawn = false;

  /// Parts of the hole that are painted.
  List<Rect> _corners = const [];
  ClientPicture? _picture;

  bool get live => _live.value;

  /// Whether the compositor shows the client here.
  bool get isHole => live && !_drawn;

  bool get _isScaled => hasSize && size.width > 0 && MatrixUtils.transformRect(getTransformTo(null), Offset.zero & size).width < size.width * 0.9;

  void _setDrawn(bool drawn, List<Rect> corners) {
    if (drawn == _drawn && listEquals(corners, _corners)) return;
    _drawn = drawn;
    _corners = corners;
    markNeedsPaint();
    // Decided after this frame was painted.
    SchedulerBinding.instance.scheduleFrame();
  }

  void _attachTo() {
    _layout._register(_clientId, this);
    _picture = _layout.pictures.of(_clientId)..addListener(_pictureChanged);
  }

  void _detachFrom() {
    _picture?.removeListener(_pictureChanged);
    _picture = null;
    _layout._unregister(_clientId, this);
  }

  void _pictureChanged() {
    if (!isHole || _corners.isNotEmpty) {
      markNeedsPaint();
    } else {
      SchedulerBinding.instance.scheduleFrame(); // the layout may wait for it
    }
  }

  set clientId(int v) {
    if (v == _clientId) return;
    if (attached) _detachFrom();
    _clientId = v;
    if (attached) _attachTo();
    markNeedsPaint();
  }

  set clientLayout(ClientLayout v) {
    if (v == _layout) return;
    if (attached) _detachFrom();
    _layout = v;
    if (attached) _attachTo();
    markNeedsPaint();
  }

  set liveListenable(ValueListenable<bool> v) {
    if (v == _live) return;
    if (attached) _live.removeListener(markNeedsPaint);
    _live = v;
    if (attached) _live.addListener(markNeedsPaint);
    markNeedsPaint();
  }

  set placeholder(Color v) {
    if (v == _placeholder) return;
    _placeholder = v;
    markNeedsPaint();
  }

  @override
  bool get isRepaintBoundary => true;

  @override
  bool get sizedByParent => true;

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.biggest;

  @override
  bool hitTestSelf(Offset position) => true;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _live.addListener(markNeedsPaint);
    _attachTo();
  }

  @override
  void detach() {
    _live.removeListener(markNeedsPaint);
    _detachFrom();
    super.detach();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final rect = offset & size;
    final canvas = context.canvas;
    final picture = _picture;
    if (isHole) {
      canvas.drawRect(rect, Paint()..blendMode = BlendMode.clear);
      if (picture == null || picture.isEmpty) return;
      for (final c in _corners) {
        _paintPicture(context, picture, offset & picture.pixels / picture.scale, clip: c.shift(offset));
      }
      return;
    }
    canvas.drawRect(rect, Paint()..color = _placeholder);
    if (picture == null || picture.isEmpty) return;
    final own = picture.pixels / picture.scale;
    // Pulled to another size the client follows a little later. At rest it
    // keeps its own, as in a hole; in an animation it stretches along.
    final fits = (own.width - size.width).abs() < 1 && (own.height - size.height).abs() < 1;
    _paintPicture(
      context,
      picture,
      live || fits ? offset & own : rect,
      clip: live && !fits ? rect : null,
      filterQuality: live ? FilterQuality.none : FilterQuality.medium,
    );
  }

  void _paintPicture(PaintingContext context, ClientPicture picture, Rect to, {Rect? clip, FilterQuality filterQuality = FilterQuality.none}) {
    if (picture.isTexture) {
      // Its content changes without a new frame from here.
      final texture = TextureLayer(rect: to, textureId: _clientId, filterQuality: filterQuality);
      if (clip == null) {
        context.addLayer(texture);
      } else {
        context.pushLayer(ClipRectLayer(clipRect: clip), (context, _) => context.addLayer(texture), Offset.zero);
      }
      return;
    }
    final canvas = context.canvas;
    if (clip != null) {
      canvas
        ..save()
        ..clipRect(clip);
    }
    canvas.drawImageRect(picture.image!, Offset.zero & picture.pixels, to, Paint()..filterQuality = filterQuality);
    if (clip != null) canvas.restore();
  }
}
