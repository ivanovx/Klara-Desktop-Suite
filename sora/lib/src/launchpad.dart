import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:klara_core/klara_core.dart';
import 'package:klara_pod/klara_pod.dart';
import 'package:klara_ui/klara_ui.dart';

import 'wallpaper.dart';

/// One icon in Launchpad: an app, or an AppImage being installed.
@immutable
class LaunchpadItem {
  const LaunchpadItem({required this.id, required this.name, required this.icon, this.pod, this.installing, this.keywords = ''});

  final String id;
  final String name;
  final String icon;

  /// Set for AppImages: these can be uninstalled here.
  final PodApp? pod;
  final PodInstall? installing;
  final String keywords;
}

/// Everything Launchpad shows, by name: the shell's apps, the installed
/// AppImages (also those the shell has no entry for) and running installs.
List<LaunchpadItem> launchpadIndex(ShellController shell, PodService pods) {
  final byPodId = {for (final a in pods.apps) podAppId(a.packageId): a};
  final items = <LaunchpadItem>[
    for (final a in shell.catalog)
      if (a.id != launcherAppId && !byPodId.containsKey(a.id)) LaunchpadItem(id: a.id, name: a.name, icon: a.iconName, keywords: a.id),
    for (final MapEntry(key: id, value: a) in byPodId.entries)
      LaunchpadItem(
        id: id,
        name: a.name,
        icon: a.iconPath ?? 'application-x-executable',
        pod: a,
        installing: pods.installs[a.packageId],
        keywords: [a.packageId, a.comment, ...a.categories].join(' '),
      ),
    for (final i in pods.installs.values)
      if (pods.app(i.packageId) == null)
        LaunchpadItem(id: podAppId(i.packageId), name: i.name, icon: 'package-x-generic', installing: i),
  ];
  return items..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
}

/// Items matching [query]: name prefix first, then the start of a word,
/// then anywhere in the name, then categories and ids.
List<LaunchpadItem> launchpadSearch(List<LaunchpadItem> items, String query) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return items;
  int rank(LaunchpadItem i) {
    final n = i.name.toLowerCase();
    if (n.startsWith(q)) return 0;
    if (n.split(RegExp(r'[\s\-_.]+')).any((w) => w.startsWith(q))) return 1;
    if (n.contains(q)) return 2;
    return i.keywords.toLowerCase().contains(q) ? 3 : 4;
  }

  return [
    for (var r = 0; r < 4; r++)
      for (final i in items)
        if (rank(i) == r) i,
  ];
}

/// Full-screen grid of all apps over the blurred wallpaper. Typing filters;
/// arrows, Return and Esc work; a long press (or ⌥) makes the icons wiggle
/// and gives AppImages an ✕ to uninstall them.
class Launchpad extends StatefulWidget {
  const Launchpad({
    super.key,
    required this.shell,
    required this.pods,
    required this.onUninstall,
    required this.onShowInFinder,
    this.bottomInset = 0,
  });

  final ShellController shell;
  final PodService pods;
  final ValueChanged<PodApp> onUninstall;
  final ValueChanged<String> onShowInFinder;

  /// Room for the Dock, which stays visible.
  final double bottomInset;

  @override
  State<Launchpad> createState() => _LaunchpadState();
}

class _LaunchpadState extends State<Launchpad> with TickerProviderStateMixin {
  late final AnimationController _show = AnimationController(vsync: this, duration: const Duration(milliseconds: 220));
  late final AnimationController _wiggle = AnimationController(vsync: this, duration: const Duration(milliseconds: 260));
  final TextEditingController _query = TextEditingController();
  final FocusNode _focus = FocusNode();
  final PageController _pages = PageController();
  bool _open = false;
  bool _editing = false;
  int _page = 0;
  int? _selected;
  double _wheel = 0;

  // From the last layout, for the arrow keys.
  int _columns = 7;
  int _perPage = 35;

  @override
  void initState() {
    super.initState();
    widget.shell.addListener(_sync);
    _sync();
  }

  void _sync() {
    if (_open == widget.shell.launchpadOpen) return;
    _open = !_open;
    if (_open) {
      _query.clear();
      _selected = null;
      _page = 0;
      if (_pages.hasClients) _pages.jumpToPage(0);
      _show.forward();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _open) _focus.requestFocus();
      });
    } else {
      _edit(false);
      _focus.unfocus();
      _show.reverse();
    }
  }

  @override
  void dispose() {
    widget.shell.removeListener(_sync);
    _show.dispose();
    _wiggle.dispose();
    _query.dispose();
    _focus.dispose();
    _pages.dispose();
    super.dispose();
  }

  List<LaunchpadItem> get _items => launchpadSearch(launchpadIndex(widget.shell, widget.pods), _query.text);

  void _close() => widget.shell.setLaunchpad(false);

  void _edit(bool on) {
    if (_editing == on) return;
    setState(() => _editing = on);
    on ? _wiggle.repeat() : _wiggle.stop();
  }

  void _launch(LaunchpadItem i) {
    if (i.installing != null) return;
    _close();
    if (widget.shell.appById(i.id) != null) {
      // Not dockActivate: choosing an app here never opens its Exposé.
      widget.shell.activate(i.id);
    } else if (i.pod != null) {
      widget.pods.launch(i.pod!.packageId);
    }
  }

  void _goPage(int p, int count) {
    if (p < 0 || p >= count || !_pages.hasClients) return;
    _pages.animateToPage(p, duration: const Duration(milliseconds: 320), curve: Curves.easeOutCubic);
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    final items = _items;
    final pages = (items.length / _perPage).ceil();
    void move(int d) {
      if (items.isEmpty) return;
      final from = _selected;
      setState(() => _selected = from == null ? _page * _perPage : (from + d).clamp(0, items.length - 1));
      _goPage(_selected! ~/ _perPage, pages);
    }

    switch (e.logicalKey) {
      case LogicalKeyboardKey.escape:
        if (_editing) {
          _edit(false);
        } else if (_query.text.isNotEmpty) {
          _query.clear();
        } else {
          _close();
        }
      case LogicalKeyboardKey.enter || LogicalKeyboardKey.numpadEnter:
        final i = _selected ?? (_query.text.trim().isEmpty ? null : 0);
        if (i != null && i < items.length) _launch(items[i]);
      case LogicalKeyboardKey.arrowRight:
        move(1);
      case LogicalKeyboardKey.arrowLeft:
        move(-1);
      case LogicalKeyboardKey.arrowDown:
        move(_columns);
      case LogicalKeyboardKey.arrowUp:
        move(-_columns);
      case LogicalKeyboardKey.pageDown:
        _goPage(_page + 1, pages);
      case LogicalKeyboardKey.pageUp:
        _goPage(_page - 1, pages);
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  Future<void> _menu(BuildContext context, LaunchpadItem i, Offset at) async {
    if (i.installing != null) return;
    final shell = widget.shell;
    final known = shell.appById(i.id) != null;
    final action = await showGlassMenu(context: context, anchor: at, items: [
      const MenuAction('open', 'Open'),
      if (known) MenuAction('pin', shell.isPinned(i.id) ? 'Remove from Dock' : 'Keep in Dock'),
      if (i.pod != null) ...[
        const MenuAction('show', 'Show in Finder'),
        const MenuDivider(),
        const MenuAction('uninstall', 'Uninstall…'),
      ],
    ]).result;
    if (!mounted) return;
    switch (action?.id) {
      case 'open':
        _launch(i);
      case 'pin':
        shell.setPinned(i.id, !shell.isPinned(i.id));
      case 'show':
        _close();
        widget.onShowInFinder(i.pod!.filePath);
      case 'uninstall':
        widget.onUninstall(i.pod!);
    }
    if (_open) _focus.requestFocus();
  }

  void _onScroll(PointerSignalEvent e, int pages) {
    if (e is! PointerScrollEvent) return;
    _wheel += e.scrollDelta.dy.abs() > e.scrollDelta.dx.abs() ? e.scrollDelta.dy : e.scrollDelta.dx;
    if (_wheel.abs() < 40) return;
    final d = _wheel.sign.toInt();
    _wheel = 0;
    if (_pages.hasClients && (_pages.page! - _page).abs() < 0.05) _goPage(_page + d, pages);
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _show,
      builder: (context, child) {
        if (_show.isDismissed) return const SizedBox.shrink();
        final t = Curves.easeOutCubic.transform(_show.value);
        return IgnorePointer(
          ignoring: !_open,
          child: Opacity(opacity: t, child: Transform.scale(scale: 1.08 - 0.08 * t, child: child)),
        );
      },
      child: Stack(children: [
        // Opaque, so the compositor sends no input to the windows below. The
        // blur alone fades out towards the screen edges.
        const Positioned.fill(child: ColoredBox(color: Color(0xFF4A4650))),
        Positioned.fill(
          child: RepaintBoundary(
            child: ClipRect(
              child: ImageFiltered(
                imageFilter: ui.ImageFilter.blur(sigmaX: 36, sigmaY: 36, tileMode: TileMode.clamp),
                child: const KlaraWallpaper(),
              ),
            ),
          ),
        ),
        const Positioned.fill(child: ColoredBox(color: Color(0x40000000))),
        Positioned.fill(
          child: ListenableBuilder(
            listenable: Listenable.merge([widget.shell, widget.pods, _query]),
            builder: (context, _) => LayoutBuilder(builder: _buildGrid),
          ),
        ),
      ]),
    );
  }

  Widget _buildGrid(BuildContext context, BoxConstraints box) {
    final items = _items;
    final side = math.max(40.0, box.maxWidth * 0.08);
    const top = 96.0;
    final gridW = box.maxWidth - 2 * side;
    final gridH = box.maxHeight - top - widget.bottomInset - 48;
    _columns = (gridW / 150).floor().clamp(3, 7);
    final rows = (gridH / 132).floor().clamp(1, 5);
    _perPage = _columns * rows;
    final pages = math.max(1, (items.length / _perPage).ceil());
    if (_selected != null && _selected! >= items.length) _selected = items.isEmpty ? null : items.length - 1;
    final shown = _page.clamp(0, pages - 1);

    return Listener(
      onPointerSignal: (e) => _onScroll(e, pages),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _editing ? _edit(false) : _close(),
        child: Column(children: [
          SizedBox(height: top, child: Center(child: _searchField())),
          Expanded(
            child: items.isEmpty
                ? Center(child: Text('No Results', style: _white(22)))
                : ScrollConfiguration(
                    behavior: ScrollConfiguration.of(context).copyWith(
                        scrollbars: false, dragDevices: {PointerDeviceKind.touch, PointerDeviceKind.mouse, PointerDeviceKind.trackpad}),
                    child: PageView.builder(
                      controller: _pages,
                      itemCount: pages,
                      onPageChanged: (p) => setState(() => _page = p),
                      itemBuilder: (context, p) => Padding(
                        padding: EdgeInsets.symmetric(horizontal: side),
                        child: Column(children: [
                          for (var r = 0; r < rows; r++)
                            Expanded(
                              child: Row(children: [
                                for (var c = 0; c < _columns; c++)
                                  Expanded(
                                    child: switch (p * _perPage + r * _columns + c) {
                                      final n when n < items.length => _tile(context, items[n], n == _selected, math.min(gridH / rows, gridW / _columns)),
                                      _ => const SizedBox.shrink(),
                                    },
                                  ),
                              ]),
                            ),
                        ]),
                      ),
                    ),
                  ),
          ),
          SizedBox(
            height: 48,
            child: pages < 2
                ? null
                : Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                    for (var p = 0; p < pages; p++)
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => _goPage(p, pages),
                        child: Padding(
                          padding: const EdgeInsets.all(6),
                          child: Container(
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(shape: BoxShape.circle, color: Color(p == shown ? 0xE6FFFFFF : 0x59FFFFFF)),
                          ),
                        ),
                      ),
                  ]),
          ),
          SizedBox(height: widget.bottomInset),
        ]),
      ),
    );
  }

  static TextStyle _white(double size, {FontWeight weight = FontWeight.w400}) => KlaraTokens.text
      .copyWith(fontSize: size, fontWeight: weight, color: const Color(0xFFFFFFFF), shadows: KlaraTokens.textOnWallpaperShadow);

  Widget _searchField() => GestureDetector(
        onTap: _focus.requestFocus, // and do not close
        child: Container(
          width: 260,
          height: 30,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: const Color(0x2EFFFFFF),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: const Color(0x40FFFFFF), width: 0.5),
          ),
          alignment: Alignment.centerLeft,
          child: Stack(children: [
            if (_query.text.isEmpty) Text('Search', style: _white(14).copyWith(color: const Color(0x99FFFFFF))),
            Focus(
              onKeyEvent: _onKey,
              child: EditableText(
                controller: _query,
                focusNode: _focus,
                style: _white(14),
                cursorColor: const Color(0xFFFFFFFF),
                backgroundCursorColor: const Color(0x33FFFFFF),
                selectionColor: const Color(0x59FFFFFF),
                maxLines: 1,
                onChanged: (_) => setState(() {
                  _selected = null;
                  if (_pages.hasClients) _pages.jumpToPage(0);
                }),
                // Return is handled in _onKey; keep the focus.
                onEditingComplete: () {},
              ),
            ),
          ]),
        ),
      );

  Widget _tile(BuildContext context, LaunchpadItem i, bool selected, double cell) {
    final size = (cell * 0.56).clamp(40.0, 96.0);
    final installing = i.installing;
    final removable = i.pod != null && installing == null;
    Widget icon = SizedBox.square(
      dimension: size,
      child: Stack(clipBehavior: Clip.none, children: [
        Opacity(opacity: installing != null ? 0.45 : 1, child: AppIcon(iconName: i.icon, size: size)),
        if (installing != null) Positioned.fill(child: CustomPaint(painter: _ProgressPainter(installing.progress))),
        if (_editing && removable)
          Positioned(
            left: -8,
            top: -8,
            child: GestureDetector(
              onTap: () => widget.onUninstall(i.pod!),
              child: Container(
                width: 24,
                height: 24,
                decoration: const BoxDecoration(color: Color(0xE6E5E5EA), shape: BoxShape.circle, boxShadow: [BoxShadow(color: Color(0x40000000), blurRadius: 3)]),
                child: CustomPaint(painter: _CrossPainter()),
              ),
            ),
          ),
      ]),
    );
    if (_editing) {
      // Neighbours wiggle out of step.
      final phase = (i.id.hashCode % 100) / 100;
      icon = AnimatedBuilder(
        animation: _wiggle,
        builder: (context, child) => Transform.rotate(angle: math.sin((_wiggle.value + phase) * 2 * math.pi) * 0.03, child: child),
        child: icon,
      );
    }
    return Center(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _editing ? _edit(false) : _launch(i),
        onLongPress: () => _edit(true),
        onSecondaryTapUp: (d) => _menu(context, i, d.globalPosition),
        child: Container(
          width: math.min(cell, size + 48),
          padding: const EdgeInsets.symmetric(vertical: 6),
          decoration: BoxDecoration(color: Color(selected ? 0x33FFFFFF : 0x00FFFFFF), borderRadius: BorderRadius.circular(14)),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            icon,
            const SizedBox(height: 8),
            Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              if (i.pod != null && installing == null && widget.pods.isNew(i.pod!.packageId))
                Container(
                  width: 8,
                  height: 8,
                  margin: const EdgeInsets.only(right: 5),
                  decoration: const BoxDecoration(color: KlaraTokens.accent, shape: BoxShape.circle),
                ),
              Flexible(
                child: Text(installing != null ? 'Installing…' : i.name,
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: _white(13, weight: FontWeight.w500)),
              ),
            ]),
          ]),
        ),
      ),
    );
  }
}

/// The pie that fills while an app installs.
class _ProgressPainter extends CustomPainter {
  _ProgressPainter(this.progress);

  final double progress;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.width * 0.24;
    canvas.drawCircle(
        c,
        r + 4,
        Paint()
          ..color = const Color(0xE6FFFFFF)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2);
    canvas.drawArc(Rect.fromCircle(center: c, radius: r), -math.pi / 2, 2 * math.pi * progress, true, Paint()..color = const Color(0xE6FFFFFF));
  }

  @override
  bool shouldRepaint(_ProgressPainter old) => old.progress != progress;
}

class _CrossPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = const Color(0xB3000000)
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    final a = size.width * 0.34, b = size.width * 0.66;
    canvas
      ..drawLine(Offset(a, a), Offset(b, b), p)
      ..drawLine(Offset(b, a), Offset(a, b), p);
  }

  @override
  bool shouldRepaint(_CrossPainter old) => false;
}
