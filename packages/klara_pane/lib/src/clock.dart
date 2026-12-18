import 'dart:async';

import 'package:flutter/widgets.dart';

/// `Wed Apr 1  9:41 AM` — ticks exactly on the minute.
class PaneClock extends StatefulWidget {
  const PaneClock({super.key, required this.style, this.use24h = false});

  final TextStyle style;
  final bool use24h;

  static const _days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  static const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

  static String format(DateTime t, {bool use24h = false}) {
    final date = '${_days[t.weekday - 1]} ${_months[t.month - 1]} ${t.day}';
    final mm = t.minute.toString().padLeft(2, '0');
    if (use24h) return '$date  ${t.hour.toString().padLeft(2, '0')}:$mm';
    final h = t.hour % 12 == 0 ? 12 : t.hour % 12;
    return '$date  $h:$mm ${t.hour < 12 ? 'AM' : 'PM'}';
  }

  @override
  State<PaneClock> createState() => _PaneClockState();
}

class _PaneClockState extends State<PaneClock> {
  DateTime _now = DateTime.now();
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _schedule();
  }

  void _schedule() {
    final now = DateTime.now();
    final next = DateTime(now.year, now.month, now.day, now.hour, now.minute + 1);
    _timer = Timer(next.difference(now), () {
      if (!mounted) return;
      setState(() => _now = DateTime.now());
      _schedule();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      Text(PaneClock.format(_now, use24h: widget.use24h), style: widget.style);
}
