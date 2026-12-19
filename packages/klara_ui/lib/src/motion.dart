import 'package:flutter/foundation.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/widgets.dart';

import 'window_pictures.dart';

/// Klara motion: everything that moves uses springs, so an animation that
/// is interrupted keeps its velocity instead of restarting.
abstract final class KlaraMotion {
  /// Windows opening, zooming, going fullscreen.
  static final SpringDescription window =
      SpringDescription.withDampingRatio(mass: 1, stiffness: 320, ratio: 0.86);

  /// Snappier spring for small things (panels sliding in).
  static final SpringDescription snappy =
      SpringDescription.withDampingRatio(mass: 1, stiffness: 520, ratio: 0.9);

  /// Animate [c] to [target] with a spring, keeping current velocity.
  static TickerFuture springTo(AnimationController c, double target, {SpringDescription? spring}) =>
      c.animateWith(SpringSimulation(spring ?? window, c.value, target, c.velocity));

  static const Duration genie = Duration(milliseconds: 520);
  static const Duration close = Duration(milliseconds: 180);
}

/// Where things are on screen, shared between independent parts of the
/// shell: the Dock publishes the rect of every tile (`app:<id>`,
/// `win:<windowId>`), the window layer reads it to aim the Genie effect.
///
/// [inFlight] lists tile keys whose content is currently drawn elsewhere
/// (a window flying into or out of the Dock), so the Dock hides them.
class ShellAnchors {
  final Map<String, Rect> _rects = {};
  final ValueNotifier<Set<String>> inFlight = ValueNotifier(const {});

  /// What the windows looked like when they were last on screen.
  final WindowPictures pictures = WindowPictures();

  /// Global rect of a tile, if visible.
  Rect? operator [](String key) => _rects[key];

  /// Replace all rects (called by the Dock after each layout).
  void publish(Map<String, Rect> rects) {
    _rects
      ..clear()
      ..addAll(rects);
  }

  void setInFlight(String key, bool flying) {
    final next = {...inFlight.value};
    flying ? next.add(key) : next.remove(key);
    if (!setEquals(next, inFlight.value)) inFlight.value = next;
  }

  void dispose() {
    inFlight.dispose();
    pictures.dispose();
  }
}

class ShellAnchorsScope extends InheritedWidget {
  const ShellAnchorsScope({super.key, required this.anchors, required super.child});

  final ShellAnchors anchors;

  static ShellAnchors? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ShellAnchorsScope>()?.anchors;

  @override
  bool updateShouldNotify(ShellAnchorsScope oldWidget) => oldWidget.anchors != anchors;
}
