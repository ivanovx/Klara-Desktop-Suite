import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import 'wayland_shell.dart';

/// Sends the on-screen rects of client surfaces to the compositor.
///
/// After every frame it collects the [ClientSurface]s that are live and
/// unscaled, orders them by [order] (the shell's stacking order, bottom
/// first) and reports them through [onLayout] when anything changed. A client
/// that is not in the list is hidden by the compositor.
class ClientLayout {
  ClientLayout({required this.onLayout, required this.order}) {
    SchedulerBinding.instance.addPersistentFrameCallback(_afterFrame);
  }

  /// Receives `[{id, x, y, w, h}, ...]`, bottom to top.
  final void Function(List<Map<String, int>> windows) onLayout;

  /// Stacking rank of a client id (higher is on top).
  final int Function(int clientId) order;

  final Map<int, RenderClientSurface> _surfaces = {};
  String _last = '';
  bool _disposed = false;

  void _register(int id, RenderClientSurface ro) => _surfaces[id] = ro;
  void _unregister(int id, RenderClientSurface ro) {
    if (_surfaces[id] == ro) _surfaces.remove(id);
    SchedulerBinding.instance.scheduleFrame();
  }

  /// Rect of a client on screen, or null while it must not be shown.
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
    final out = <Map<String, int>>[];
    for (final id in ids) {
      final r = placementOf(_surfaces[id]!);
      if (r == null) continue;
      out.add({'id': id, 'x': r.left.round(), 'y': r.top.round(), 'w': r.width.round(), 'h': r.height.round()});
    }
    final key = out.toString();
    if (key == _last) return;
    _last = key;
    onLayout(out);
  }

  /// Forget what was sent, so the next frame reports again (after the
  /// compositor restarted its view of the clients).
  void invalidate() {
    _last = '';
    SchedulerBinding.instance.scheduleFrame();
  }

  void dispose() => _disposed = true;
}

/// The area where a Wayland client shows through Sora.
///
/// While [live] it paints fully transparent pixels (a "hole"): the
/// compositor puts the client's surface below Sora at the same place and
/// sends pointer input over transparent pixels to the client. Otherwise
/// (opening, Exposé, Space slide, geometry spring) it paints a neutral
/// placeholder and the client is hidden, until external textures let Sora
/// draw the client itself.
class ClientSurface extends LeafRenderObjectWidget {
  const ClientSurface({
    super.key,
    required this.clientId,
    required this.layout,
    required this.live,
    this.placeholder = const Color(0xFFF2F2F5),
  });

  final int clientId;
  final ClientLayout layout;
  final ValueListenable<bool> live;
  final Color placeholder;

  @override
  RenderClientSurface createRenderObject(BuildContext context) =>
      RenderClientSurface(clientId: clientId, layout: layout, live: live, placeholder: placeholder);

  @override
  void updateRenderObject(BuildContext context, RenderClientSurface ro) {
    ro
      ..clientId = clientId
      ..clientLayout = layout
      ..liveListenable = live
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

  bool get live => _live.value;

  set clientId(int v) {
    if (v == _clientId) return;
    if (attached) _layout._unregister(_clientId, this);
    _clientId = v;
    if (attached) _layout._register(_clientId, this);
  }

  set clientLayout(ClientLayout v) {
    if (v == _layout) return;
    if (attached) _layout._unregister(_clientId, this);
    _layout = v;
    if (attached) _layout._register(_clientId, this);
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
    _layout._register(_clientId, this);
  }

  @override
  void detach() {
    _live.removeListener(markNeedsPaint);
    _layout._unregister(_clientId, this);
    super.detach();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final rect = offset & size;
    if (live) {
      context.canvas.drawRect(rect, Paint()..blendMode = BlendMode.clear);
    } else {
      context.canvas.drawRect(rect, Paint()..color = _placeholder);
    }
  }
}
