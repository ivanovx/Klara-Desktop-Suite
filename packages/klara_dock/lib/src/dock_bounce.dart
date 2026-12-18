import 'package:flutter/widgets.dart';

/// Launch bounce: the icon hops on a gravity arc while [bouncing] is true,
/// then finishes the current hop and lands, never stopping mid-air.
class DockBounce extends StatefulWidget {
  const DockBounce({super.key, required this.bouncing, required this.height, required this.child});

  final bool bouncing;
  final double height;
  final Widget child;

  @override
  State<DockBounce> createState() => _DockBounceState();
}

class _DockBounceState extends State<DockBounce> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 560),
  );

  @override
  void initState() {
    super.initState();
    if (widget.bouncing) _c.repeat();
  }

  @override
  void didUpdateWidget(DockBounce old) {
    super.didUpdateWidget(old);
    if (widget.bouncing && !old.bouncing) {
      _c.repeat();
    } else if (!widget.bouncing && old.bouncing && _c.isAnimating) {
      // Land: finish this hop, then rest at 0.
      _c.animateTo(1).whenComplete(() {
        if (mounted && !widget.bouncing) _c.value = 0;
      });
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _c,
      child: widget.child,
      builder: (context, child) {
        final t = _c.value;
        // Parabola = constant gravity: fast take-off, hang, fast landing.
        final dy = -widget.height * 4 * t * (1 - t);
        return Transform.translate(offset: Offset(0, dy), child: child);
      },
    );
  }
}
