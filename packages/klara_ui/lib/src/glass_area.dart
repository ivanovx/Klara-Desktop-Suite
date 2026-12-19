import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Says which window the glass below it in the tree belongs to. Without one
/// glass lies above all windows (Dock, menus, panels).
class GlassLevel extends InheritedWidget {
  const GlassLevel({super.key, required this.windowId, required super.child});

  final int windowId;

  static int? of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<GlassLevel>()?.windowId;

  @override
  bool updateShouldNotify(GlassLevel old) => old.windowId != windowId;
}

/// Marks an area that blurs what is behind it. What is behind must then be
/// painted by Flutter: see `ClientLayout` in klara_wayland.
class GlassArea extends SingleChildRenderObjectWidget {
  const GlassArea({super.key, super.child});

  /// All glass that is painted now, in screen coordinates.
  static Iterable<({Rect rect, int? windowId})> onScreen() sync* {
    for (final a in _RenderGlassArea._all) {
      final r = a._visibleRect();
      if (r != null) yield (rect: r, windowId: a.windowId);
    }
  }

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderGlassArea(GlassLevel.of(context));

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) =>
      (renderObject as _RenderGlassArea).windowId = GlassLevel.of(context);
}

class _RenderGlassArea extends RenderProxyBox {
  _RenderGlassArea(this.windowId);

  static final Set<_RenderGlassArea> _all = {};

  int? windowId;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _all.add(this);
  }

  @override
  void detach() {
    _all.remove(this);
    super.detach();
  }

  Rect? _visibleRect() {
    if (!attached || !hasSize || size.isEmpty) return null;
    // Faded out or offstage.
    RenderObject child = this;
    for (var p = parent; p != null; child = p, p = p.parent) {
      if (!p.paintsChild(child)) return null;
    }
    return MatrixUtils.transformRect(getTransformTo(null), Offset.zero & size);
  }
}
