import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// Sends the on-screen rects of client surfaces to the compositor.
///
/// After every frame it collects the [ClientSurface]s that are live and
/// unscaled, orders them by [order] (the shell's stacking order, bottom
/// first) and reports them through [onLayout] when anything changed. A client
/// that is not in the list is hidden by the compositor.
class ClientLayout {
  ClientLayout({required this.onLayout, required this.order, this.onWatch}) {
    SchedulerBinding.instance.addPersistentFrameCallback(_afterFrame);
  }

  /// Receives `[{id, x, y, w, h}, ...]`, bottom to top.
  final void Function(List<Map<String, int>> windows) onLayout;

  /// Receives the clients that are drawn from pictures right now, so the
  /// compositor keeps those pictures fresh.
  final void Function(List<int> clientIds)? onWatch;

  /// Stacking rank of a client id (higher is on top).
  final int Function(int clientId) order;

  final Map<int, RenderClientSurface> _surfaces = {};
  String _last = '';
  List<int> _watched = const [];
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
    final watched = <int>[];
    for (final id in ids) {
      final r = placementOf(_surfaces[id]!);
      if (r == null) {
        watched.add(id);
        continue;
      }
      out.add({'id': id, 'x': r.left.round(), 'y': r.top.round(), 'w': r.width.round(), 'h': r.height.round()});
    }
    if (!listEquals(watched, _watched)) {
      _watched = watched;
      onWatch?.call(watched);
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
    _watched = const [];
    SchedulerBinding.instance.scheduleFrame();
  }

  void dispose() => _disposed = true;
}

/// The area where a Wayland client shows through Sora.
///
/// While [live] it paints fully transparent pixels (a "hole"): the
/// compositor puts the client's surface below Sora at the same place and
/// sends pointer input over transparent pixels to the client. Otherwise
/// (opening, Exposé, Space slide, geometry spring) the client is hidden and
/// its latest [picture] is painted, or a neutral placeholder before the
/// first one arrived.
class ClientSurface extends LeafRenderObjectWidget {
  const ClientSurface({
    super.key,
    required this.clientId,
    required this.layout,
    required this.live,
    this.picture,
    this.placeholder = const Color(0xFFF2F2F5),
  });

  final int clientId;
  final ClientLayout layout;
  final ValueListenable<bool> live;
  final ValueListenable<ui.Image?>? picture;
  final Color placeholder;

  @override
  RenderClientSurface createRenderObject(BuildContext context) =>
      RenderClientSurface(clientId: clientId, layout: layout, live: live, picture: picture, placeholder: placeholder);

  @override
  void updateRenderObject(BuildContext context, RenderClientSurface ro) {
    ro
      ..clientId = clientId
      ..clientLayout = layout
      ..liveListenable = live
      ..picture = picture
      ..placeholder = placeholder;
  }
}

class RenderClientSurface extends RenderBox {
  RenderClientSurface({
    required int clientId,
    required ClientLayout layout,
    required ValueListenable<bool> live,
    ValueListenable<ui.Image?>? picture,
    required Color placeholder,
  })  : _clientId = clientId,
        _layout = layout,
        _live = live,
        _picture = picture,
        _placeholder = placeholder;

  int _clientId;
  ClientLayout _layout;
  ValueListenable<bool> _live;
  ValueListenable<ui.Image?>? _picture;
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

  set picture(ValueListenable<ui.Image?>? v) {
    if (v == _picture) return;
    if (attached) _picture?.removeListener(_onPicture);
    _picture = v;
    if (attached) _picture?.addListener(_onPicture);
    markNeedsPaint();
  }

  void _onPicture() {
    if (!live) markNeedsPaint();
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
    _picture?.addListener(_onPicture);
    _layout._register(_clientId, this);
  }

  @override
  void detach() {
    _live.removeListener(markNeedsPaint);
    _picture?.removeListener(_onPicture);
    _layout._unregister(_clientId, this);
    super.detach();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final rect = offset & size;
    final image = _picture?.value;
    if (live) {
      context.canvas.drawRect(rect, Paint()..blendMode = BlendMode.clear);
      return;
    }
    context.canvas.drawRect(rect, Paint()..color = _placeholder);
    if (image != null) {
      context.canvas.drawImageRect(
        image,
        Offset.zero & Size(image.width.toDouble(), image.height.toDouble()),
        rect,
        Paint()..filterQuality = FilterQuality.medium,
      );
    }
  }
}
