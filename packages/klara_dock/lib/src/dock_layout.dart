import 'dart:math' as math;

import 'package:flutter/foundation.dart';

enum DockSlotKind { app, separator, folder, minimized, trash }

extension DockSlotKindX on DockSlotKind {
  bool get magnifies => this != DockSlotKind.separator;
}

/// Size and feel of the Dock.
@immutable
class DockMetrics {
  const DockMetrics({
    this.iconSize = 54,
    this.maxScale = 1.7,
    this.gap = 6,
    this.padding = 6,
    this.separatorWidth = 17,
    this.influence = 3.0,
    this.bottomMargin = 8,
  });

  /// Icon edge at rest.
  final double iconSize;

  /// Scale of the icon directly under the cursor.
  final double maxScale;

  /// Horizontal space between icons.
  final double gap;

  /// Space between icons and the Dock edge (concentric radius uses it).
  final double padding;
  final double separatorWidth;

  /// Half-width of the magnification bump, in resting icon widths.
  final double influence;

  /// Distance from the screen bottom to the Dock.
  final double bottomMargin;

  DockMetrics copyWith({double? iconSize, double? maxScale}) => DockMetrics(
        iconSize: iconSize ?? this.iconSize,
        maxScale: maxScale ?? this.maxScale,
        gap: gap,
        padding: padding,
        separatorWidth: separatorWidth,
        influence: influence,
        bottomMargin: bottomMargin,
      );

  double get barHeight => iconSize + padding * 2;
  double get maxIconSize => iconSize * maxScale;
  double get iconRadius => iconSize * 0.225;
  double get barRadius => iconRadius + padding;
}

@immutable
class DockSlotGeometry {
  const DockSlotGeometry({required this.left, required this.width, required this.scale});

  /// Left edge, relative to the left edge of the resting (unmagnified) Dock content.
  final double left;
  final double width;
  final double scale;

  double get center => left + width / 2;
  double get right => left + width;
}

@immutable
class DockLayoutResult {
  const DockLayoutResult(this.slots, this.left, this.width);

  final List<DockSlotGeometry> slots;

  /// Left edge of the magnified content relative to the resting content.
  final double left;
  final double width;

  double get right => left + width;
}

/// Pure layout math for the Dock, kept separate so it can be unit-tested.
///
/// Magnification is computed on the *resting* layout, so the cursor-to-icon
/// mapping does not feed back on itself. The magnified row is then shifted
/// so the point under the cursor stays fixed: the Dock grows around the
/// pointer instead of sliding items away from it.
abstract final class DockLayout {
  static double slotBaseWidth(DockSlotKind kind, DockMetrics m) =>
      kind.magnifies ? m.iconSize + m.gap : m.separatorWidth;

  static double baseWidth(List<DockSlotKind> kinds, DockMetrics m) =>
      kinds.fold(0.0, (sum, k) => sum + slotBaseWidth(k, m));

  /// Cosine bump: 1 at the cursor, 0 at [DockMetrics.influence] icons away.
  static double scaleAt(double distance, DockMetrics m, double hover) {
    final range = m.iconSize * m.influence;
    if (distance >= range) return 1;
    final t = (math.cos(math.pi * distance / range) + 1) / 2;
    return 1 + (m.maxScale - 1) * t * hover;
  }

  /// [pointerX] is relative to the resting content's left edge, or null when
  /// the cursor is not over the Dock. [hover] (0..1) fades magnification.
  static DockLayoutResult compute({
    required List<DockSlotKind> kinds,
    required DockMetrics metrics,
    required double? pointerX,
    required double hover,
  }) {
    final m = metrics;
    final active = pointerX != null && hover > 0;

    final baseLefts = <double>[];
    final baseWidths = <double>[];
    var x = 0.0;
    for (final k in kinds) {
      final w = slotBaseWidth(k, m);
      baseLefts.add(x);
      baseWidths.add(w);
      x += w;
    }
    final total = x;

    final scales = <double>[];
    final widths = <double>[];
    for (var i = 0; i < kinds.length; i++) {
      final k = kinds[i];
      var s = 1.0;
      if (active && k.magnifies) {
        s = scaleAt((pointerX - (baseLefts[i] + baseWidths[i] / 2)).abs(), m, hover);
      }
      scales.add(s);
      widths.add(k.magnifies ? m.iconSize * s + m.gap : m.separatorWidth);
    }

    // Keep the point under the cursor fixed.
    var offset = 0.0;
    if (active && kinds.isNotEmpty) {
      final p = pointerX.clamp(0.0, total);
      var magLeft = 0.0;
      var mapped = magLeft;
      for (var i = 0; i < kinds.length; i++) {
        final bl = baseLefts[i], bw = baseWidths[i];
        if (p <= bl + bw || i == kinds.length - 1) {
          mapped = magLeft + ((p - bl) / bw).clamp(0.0, 1.0) * widths[i];
          break;
        }
        magLeft += widths[i];
      }
      offset = p - mapped;
    }

    final slots = <DockSlotGeometry>[];
    var cursor = offset;
    for (var i = 0; i < kinds.length; i++) {
      slots.add(DockSlotGeometry(left: cursor, width: widths[i], scale: scales[i]));
      cursor += widths[i];
    }
    return DockLayoutResult(slots, offset, cursor - offset);
  }
}
