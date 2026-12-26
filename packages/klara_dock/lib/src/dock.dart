import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:klara_core/klara_core.dart';
import 'package:klara_ui/klara_ui.dart';

import 'dock_bounce.dart';
import 'dock_layout.dart';

/// A folder pinned to the right side of the Dock (e.g. Downloads).
@immutable
class DockFolder {
  const DockFolder({required this.id, required this.name, required this.iconName});

  final String id;
  final String name;
  final String iconName;
}

class _Item {
  const _Item({
    required this.key,
    required this.kind,
    this.app,
    this.window,
    this.folder,
    this.running = false,
    this.launching = false,
    this.attention = false,
    this.pinned = false,
  });

  final String key;
  final DockSlotKind kind;
  final AppEntry? app;
  final ShellWindow? window;
  final DockFolder? folder;
  final bool running;
  final bool launching;
  final bool attention;
  final bool pinned;

  String get label => switch (kind) {
        DockSlotKind.app => app!.name,
        DockSlotKind.minimized => window!.title,
        DockSlotKind.folder => folder!.name,
        DockSlotKind.trash => 'Trash',
        DockSlotKind.separator => '',
      };
}

/// The Klara Dock.
///
/// Layout, left to right: pinned apps │ running unpinned apps │
/// folders, minimized windows, Trash.
class Dock extends StatefulWidget {
  const Dock({
    super.key,
    required this.controller,
    this.metrics = const DockMetrics(),
    this.folders = const [DockFolder(id: 'downloads', name: 'Downloads', iconName: 'folder-download')],
    this.onOpenFolder,
    this.onOpenTrash,
    this.onShowAppInFinder,
    this.trashFull = false,
    this.onDropToTrash,
    this.onDropToFolder,
    this.onEmptyTrash,
  });

  /// Trash holds items (full-trash icon, Empty Trash enabled).
  final bool trashFull;

  /// Files dragged from Finder or the desktop onto Trash.
  final ValueChanged<List<String>>? onDropToTrash;

  /// Files dragged onto a Dock folder (e.g. Downloads).
  final void Function(DockFolder folder, List<String> paths)? onDropToFolder;
  final VoidCallback? onEmptyTrash;

  final ShellController controller;
  final DockMetrics metrics;
  final List<DockFolder> folders;
  final ValueChanged<DockFolder>? onOpenFolder;

  /// Clicking Trash (default: just activate Finder).
  final VoidCallback? onOpenTrash;

  /// "Show in Finder" on an app icon (default: just activate Finder).
  final ValueChanged<AppEntry>? onShowAppInFinder;

  /// Vertical room the Dock needs (bar + magnified icons + label).
  static double heightFor(DockMetrics m) => m.bottomMargin + m.padding + m.maxIconSize + 52;

  /// Space at the bottom of the screen that zoomed windows leave free.
  static double reservedHeight(DockMetrics m) => m.bottomMargin * 2 + m.barHeight;

  @override
  State<Dock> createState() => _DockState();
}

class _DockState extends State<Dock> with SingleTickerProviderStateMixin {
  late final AnimationController _hover = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 160),
    reverseDuration: const Duration(milliseconds: 240),
  );
  final _hoverCurve = CurveTween(curve: Curves.easeOutCubic);

  /// Pointer x relative to the resting content's left edge.
  double? _pointerX;
  double _baseLeft = 0;
  bool _menuOpen = false;

  // Drag-to-reorder / drag-out-to-remove of pinned apps.
  String? _dragAppId;
  Offset? _dragLocal; // pointer in Dock-local coordinates
  bool _dragRemoving = false;
  double _lastHeight = 0;
  DockMetrics _m = const DockMetrics(); // metrics after fit-to-screen

  @override
  void dispose() {
    _hover.dispose();
    super.dispose();
  }

  List<_Item> _collectItems() {
    final c = widget.controller;
    final running = c.runningApps;
    final items = <_Item>[];

    _Item appItem(AppEntry app, {required bool pinned}) => _Item(
          key: 'app:${app.id}',
          kind: DockSlotKind.app,
          app: app,
          pinned: pinned,
          running: running[app.id] == AppRunState.running,
          launching: running[app.id] == AppRunState.launching,
          attention: c.attentionApps.contains(app.id),
        );

    for (final id in c.pinnedAppIds) {
      final app = c.appById(id);
      if (app != null) items.add(appItem(app, pinned: true));
    }
    final extra = [
      for (final id in running.keys)
        if (!c.isPinned(id) && c.appById(id) != null) c.appById(id)!,
    ];
    if (extra.isNotEmpty) {
      items.add(const _Item(key: 'sep:running', kind: DockSlotKind.separator));
      for (final app in extra) {
        items.add(appItem(app, pinned: false));
      }
    }
    items.add(const _Item(key: 'sep:trash', kind: DockSlotKind.separator));
    for (final f in widget.folders) {
      items.add(_Item(key: 'folder:${f.id}', kind: DockSlotKind.folder, folder: f));
    }
    for (final w in c.windows.where((w) => w.minimized)) {
      items.add(_Item(key: 'win:${w.id}', kind: DockSlotKind.minimized, window: w, app: c.appById(w.appId)));
    }
    items.add(const _Item(key: 'trash', kind: DockSlotKind.trash));
    return items;
  }

  void _onHover(Offset local) {
    if (_menuOpen) return;
    setState(() => _pointerX = local.dx - _baseLeft);
    _hover.forward();
  }

  void _onExit() {
    if (_menuOpen || _dragAppId != null) return;
    _hover.reverse();
  }

  Offset _toLocal(Offset global) => (context.findRenderObject()! as RenderBox).globalToLocal(global);

  void _dragStart(_Item item, Offset global) {
    if (item.kind != DockSlotKind.app || !item.pinned) return;
    setState(() {
      _dragAppId = item.app!.id;
      _dragLocal = _toLocal(global);
      _dragRemoving = false;
    });
  }

  void _dragUpdate(Offset global, List<_Item> items, DockLayoutResult layout) {
    final id = _dragAppId;
    if (id == null) return;
    final local = _toLocal(global);
    final m = _m;
    // Pulled well above the bar → "Remove" (Finder cannot be removed).
    final barTop = _lastHeight - m.bottomMargin - m.barHeight;
    final removing = local.dy < barTop - m.iconSize * 1.2 && !(widget.controller.appById(id)?.persistent ?? false);
    setState(() {
      _dragLocal = local;
      _dragRemoving = removing;
      _pointerX = local.dx - _baseLeft;
    });
    if (removing) return;
    // Live reorder: count pinned slots (other than the dragged one) whose
    // centre lies left of the pointer.
    final px = local.dx - _baseLeft;
    var target = 0;
    for (var i = 0; i < items.length; i++) {
      final it = items[i];
      if (it.kind != DockSlotKind.app || !it.pinned || it.app!.id == id) continue;
      if (layout.slots[i].center < px) target++;
    }
    widget.controller.movePinned(id, target);
  }

  void _dragEnd() {
    final id = _dragAppId;
    if (id == null) return;
    if (_dragRemoving) {
      widget.controller.setPinned(id, false);
      _hover.reverse();
    }
    setState(() {
      _dragAppId = null;
      _dragLocal = null;
      _dragRemoving = false;
    });
  }

  void _onTap(_Item item) {
    final c = widget.controller;
    switch (item.kind) {
      case DockSlotKind.app:
        c.dockActivate(item.app!.id);
      case DockSlotKind.minimized:
        c.restoreWindow(item.window!.id);
      case DockSlotKind.folder:
        widget.onOpenFolder?.call(item.folder!);
        if (widget.onOpenFolder == null) c.activate(finderAppId);
      case DockSlotKind.trash:
        widget.onOpenTrash?.call();
        if (widget.onOpenTrash == null) c.activate(finderAppId);
      case DockSlotKind.separator:
        break;
    }
  }

  List<MenuEntry> _menuFor(_Item item) {
    final c = widget.controller;
    switch (item.kind) {
      case DockSlotKind.app:
        final app = item.app!;
        final wins = c.windows.where((w) => w.appId == app.id).toList();
        return [
          for (final w in wins) MenuAction('win:${w.id}', w.title + (w.minimized ? '  (minimized)' : '')),
          if (wins.isNotEmpty) const MenuDivider(),
          MenuAction('keep', 'Keep in Dock', checked: item.pinned, enabled: !app.persistent),
          const MenuAction('show_in_finder', 'Show in Finder'),
          const MenuDivider(),
          if (item.running || item.launching)
            MenuAction('quit', 'Quit', enabled: !app.persistent)
          else
            const MenuAction('open', 'Open'),
        ];
      case DockSlotKind.minimized:
        return const [MenuAction('restore', 'Restore'), MenuAction('close', 'Close')];
      case DockSlotKind.folder:
        return const [MenuAction('open', 'Open'), MenuAction('show_in_finder', 'Show in Finder')];
      case DockSlotKind.trash:
        return [
          const MenuAction('open', 'Open'),
          const MenuDivider(),
          MenuAction('empty_trash', 'Empty Trash', enabled: widget.trashFull && widget.onEmptyTrash != null),
        ];
      case DockSlotKind.separator:
        return const [];
    }
  }

  Future<void> _showMenu(_Item item, BuildContext tileContext) async {
    final box = tileContext.findRenderObject() as RenderBox?;
    if (box == null) return;
    final anchor = box.localToGlobal(Offset(box.size.width / 2, -12));
    setState(() => _menuOpen = true);
    _hover.reverse();
    final handle = showGlassMenu(
      context: context,
      anchor: anchor,
      items: _menuFor(item),
      above: true,
      align: GlassMenuAlign.center,
    );
    final action = await handle.result;
    if (!mounted) return;
    setState(() => _menuOpen = false);
    if (action == null) return;

    final c = widget.controller;
    final id = action.id;
    if (id.startsWith('win:')) {
      final wid = int.parse(id.substring(4));
      c.restoreWindow(wid);
      return;
    }
    switch ((item.kind, id)) {
      case (DockSlotKind.app, 'keep'):
        c.setPinned(item.app!.id, !item.pinned);
      case (DockSlotKind.app, 'quit'):
        c.quit(item.app!.id);
      case (DockSlotKind.app, 'open'):
        c.launch(item.app!.id);
      case (DockSlotKind.minimized, 'restore'):
        c.restoreWindow(item.window!.id);
      case (DockSlotKind.minimized, 'close'):
        c.closeWindow(item.window!.id);
      case (DockSlotKind.app, 'show_in_finder') when widget.onShowAppInFinder != null:
        widget.onShowAppInFinder!(item.app!);
      case (DockSlotKind.trash, 'empty_trash'):
        widget.onEmptyTrash?.call();
      case (DockSlotKind.folder, 'show_in_finder'):
        _onTap(item);
      case (_, 'show_in_finder'):
        c.activate(finderAppId);
      case (_, 'open'):
        _onTap(item);
      default:
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final anchors = ShellAnchorsScope.maybeOf(context);
    return ListenableBuilder(
      listenable: Listenable.merge([widget.controller, _hover, anchors?.inFlight]),
      builder: (context, _) => LayoutBuilder(builder: _buildDock),
    );
  }

  Widget _tile(_Item item, double size, List<_Item> items, DockLayoutResult layout, {required bool hidden}) {
    final draggable = item.kind == DockSlotKind.app && item.pinned;
    return _DockTile(
      item: item,
      size: size,
      hidden: hidden,
      bounceHeight: _m.iconSize * 0.6,
      onTap: () => _onTap(item),
      onMenu: (ctx) => _showMenu(item, ctx),
      onDragStart: draggable ? (g) {
        _hover.forward();
        _dragStart(item, g);
      } : null,
      onDragUpdate: draggable ? (g) => _dragUpdate(g, items, layout) : null,
      onDragEnd: draggable ? _dragEnd : null,
      trashFull: widget.trashFull,
      onDropFiles: switch (item.kind) {
        DockSlotKind.trash => widget.onDropToTrash,
        DockSlotKind.folder when widget.onDropToFolder != null => (paths) => widget.onDropToFolder!(item.folder!, paths),
        _ => null,
      },
    );
  }

  /// Like macOS: when the Dock would not fit the screen, icons shrink.
  DockMetrics _fitted(double maxWidth, List<DockSlotKind> kinds) {
    final m = widget.metrics;
    final available = maxWidth - 24 - m.padding * 2;
    final natural = DockLayout.baseWidth(kinds, m);
    if (natural <= available) return m;
    final seps = kinds.where((k) => !k.magnifies).length * m.separatorWidth;
    final icons = kinds.where((k) => k.magnifies).length;
    final iconSize = ((available - seps) / icons - m.gap).clamp(16.0, m.iconSize);
    return m.copyWith(iconSize: iconSize);
  }

  Widget _buildDock(BuildContext context, BoxConstraints constraints) {
    final m = _fitted(constraints.maxWidth, [for (final i in _collectItems()) i.kind]);
    final glass = GlassSettings.of(context);
    _m = m;
    _lastHeight = Dock.heightFor(m);
    final all = _collectItems();
    final draggedKey = _dragAppId == null ? null : 'app:$_dragAppId';
    // While being pulled out, the dragged icon's slot collapses — but its
    // tile stays mounted (zero-size) so the drag gesture keeps running.
    final items = _dragRemoving ? all.where((i) => i.key != draggedKey).toList() : all;
    final removedTile = _dragRemoving ? all.where((i) => i.key == draggedKey).firstOrNull : null;
    final kinds = [for (final i in items) i.kind];
    final hover = _hoverCurve.transform(_hover.value);
    final dragging = _dragAppId != null;

    final baseWidth = DockLayout.baseWidth(kinds, m);
    _baseLeft = (constraints.maxWidth - baseWidth) / 2;
    final layout = DockLayout.compute(kinds: kinds, metrics: m, pointerX: _pointerX, hover: hover);

    // Bar extends `padding` past the icons; slots already carry gap/2 per side.
    final inset = m.padding - m.gap / 2;
    final barLeft = _baseLeft + layout.left - inset;
    final barWidth = layout.width + inset * 2;
    final iconBottom = m.bottomMargin + m.padding;

    var tallest = m.iconSize;
    int? hoveredIndex;
    for (var i = 0; i < items.length; i++) {
      final s = layout.slots[i];
      final size = m.iconSize * s.scale;
      if (size > tallest) tallest = size;
      final px = _pointerX;
      if (px != null && hover > 0.5 && !_menuOpen && !dragging && kinds[i].magnifies && px >= s.left && px < s.right) {
        hoveredIndex = i;
      }
    }

    final dotColor = glass.dark ? const Color(0xCCFFFFFF) : const Color(0xB3000000);
    final anchors = ShellAnchorsScope.maybeOf(context);
    final inFlight = anchors?.inFlight.value ?? const <String>{};
    final tileRects = <String, Rect>{};
    if (anchors != null) {
      // Publish tile rects in global coordinates once laid out.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final box = context.findRenderObject() as RenderBox?;
        if (box == null || !box.hasSize) return;
        final origin = box.localToGlobal(Offset.zero);
        anchors.publish({for (final e in tileRects.entries) e.key: e.value.shift(origin)});
      });
    }
    final children = <Widget>[
      // Invisible hit area: bar plus the magnified icons above it, so moving
      // between tall icons never "leaves" the Dock.
      Positioned(
        left: barLeft,
        width: barWidth,
        bottom: m.bottomMargin,
        height: m.padding + tallest + 6,
        child: const ColoredBox(color: Color(0x00000000)),
      ),
      Positioned(
        left: barLeft,
        width: barWidth,
        bottom: m.bottomMargin,
        height: m.barHeight,
        child: GlassSurface(
          borderRadius: BorderRadius.circular(m.barRadius),
          blurSigma: 26,
          elevation: 0.8,
          child: const SizedBox.expand(),
        ),
      ),
    ];

    for (var i = 0; i < items.length; i++) {
      final item = items[i];
      final s = layout.slots[i];
      if (item.kind == DockSlotKind.separator) {
        children.add(Positioned(
          left: _baseLeft + s.center - 0.5,
          bottom: m.bottomMargin + m.padding + m.iconSize * 0.12,
          width: 1,
          height: m.iconSize * 0.76,
          child: ColoredBox(
            color: (glass.dark ? const Color(0xFFFFFFFF) : const Color(0xFF000000)).withValues(alpha: 0.22),
          ),
        ));
        continue;
      }
      final size = m.iconSize * s.scale;
      final left = _baseLeft + s.left + m.gap / 2;
      tileRects[item.key] = Rect.fromLTWH(left, Dock.heightFor(m) - iconBottom - size, size, size);
      children.add(Positioned(
        key: ValueKey(item.key),
        left: left,
        bottom: iconBottom,
        width: size,
        height: size,
        child: _tile(item, size, items, layout, hidden: item.key == draggedKey || inFlight.contains(item.key)),
      ));
      if (item.running) {
        children.add(Positioned(
          left: _baseLeft + s.center - 2,
          bottom: m.bottomMargin + 2,
          width: 4,
          height: 4,
          child: DecoratedBox(decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle)),
        ));
      }
    }

    if (hoveredIndex != null) {
      final s = layout.slots[hoveredIndex];
      children.add(Positioned(
        left: _baseLeft + s.center,
        bottom: iconBottom + m.iconSize * s.scale + 12,
        child: IgnorePointer(
          child: FractionalTranslation(
            translation: const Offset(-0.5, 0),
            child: _DockLabel(text: items[hoveredIndex].label),
          ),
        ),
      ));
    }

    if (removedTile != null) {
      children.add(Positioned(
        key: ValueKey(removedTile.key),
        left: 0,
        bottom: 0,
        width: 0,
        height: 0,
        child: _tile(removedTile, 0, items, layout, hidden: true),
      ));
    }

    // The icon following the pointer while dragging.
    final dragLocal = _dragLocal;
    if (dragging && dragLocal != null) {
      final app = widget.controller.appById(_dragAppId!);
      if (app != null) {
        final size = m.iconSize * (_dragRemoving ? 1.0 : m.maxScale);
        children.add(Positioned(
          left: dragLocal.dx - size / 2,
          top: dragLocal.dy - size / 2,
          child: IgnorePointer(
            key: const ValueKey('dock-drag-icon'),
            child: Opacity(
              opacity: _dragRemoving ? 0.7 : 1,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AppIcon(iconName: app.iconName, size: size),
                  if (_dragRemoving) ...[
                    const SizedBox(height: 6),
                    const _DockLabel(text: 'Remove'),
                  ],
                ],
              ),
            ),
          ),
        ));
      }
    }

    return SizedBox(
      width: constraints.maxWidth,
      height: Dock.heightFor(m),
      child: MouseRegion(
        hitTestBehavior: HitTestBehavior.deferToChild,
        onHover: (e) => _onHover(e.localPosition),
        onExit: (_) => _onExit(),
        child: Stack(clipBehavior: Clip.none, children: children),
      ),
    );
  }
}

class _DockTile extends StatelessWidget {
  const _DockTile({
    required this.item,
    required this.size,
    required this.bounceHeight,
    required this.onTap,
    required this.onMenu,
    this.hidden = false,
    this.onDragStart,
    this.onDragUpdate,
    this.onDragEnd,
    this.trashFull = false,
    this.onDropFiles,
  });

  final bool trashFull;

  /// Accepts files dropped on this tile (Trash, folders).
  final ValueChanged<List<String>>? onDropFiles;
  final _Item item;
  final double size;
  final double bounceHeight;
  final VoidCallback onTap;
  final ValueChanged<BuildContext> onMenu;

  /// Slot stays (as a gap) but the icon is drawn by the drag overlay.
  final bool hidden;
  final ValueChanged<Offset>? onDragStart;
  final ValueChanged<Offset>? onDragUpdate;
  final VoidCallback? onDragEnd;

  @override
  Widget build(BuildContext context) {
    final Widget icon = hidden ? const SizedBox.shrink() : switch (item.kind) {
      DockSlotKind.app => AppIcon(iconName: item.app!.iconName, size: size),
      DockSlotKind.folder => AppIcon(iconName: item.folder!.iconName, size: size),
      DockSlotKind.trash => AppIcon(iconName: trashFull ? 'user-trash-full' : 'user-trash', size: size),
      DockSlotKind.minimized => _MinimizedThumb(window: item.window!, app: item.app, size: size),
      DockSlotKind.separator => const SizedBox.shrink(),
    };
    final tile = _gestures(context, icon);
    final drop = onDropFiles;
    if (drop == null) return tile;
    return DragTarget<FileDrag>(
      onWillAcceptWithDetails: (d) => d.data.paths.isNotEmpty,
      onAcceptWithDetails: (d) => drop(d.data.paths),
      builder: (context, candidates, _) => AnimatedScale(
        scale: candidates.isEmpty ? 1 : 1.15,
        duration: const Duration(milliseconds: 150),
        child: tile,
      ),
    );
  }

  Widget _gestures(BuildContext context, Widget icon) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      onSecondaryTap: () => onMenu(context),
      onPanStart: onDragStart == null ? null : (d) => onDragStart!(d.globalPosition),
      onPanUpdate: onDragUpdate == null ? null : (d) => onDragUpdate!(d.globalPosition),
      onPanEnd: onDragEnd == null ? null : (_) => onDragEnd!(),
      onPanCancel: onDragEnd,
      child: DockBounce(bouncing: item.launching || item.attention, height: bounceHeight, child: icon),
    );
  }
}

/// A minimized window: its picture with the app's icon in the corner.
class _MinimizedThumb extends StatelessWidget {
  const _MinimizedThumb({required this.window, required this.app, required this.size});

  final ShellWindow window;
  final AppEntry? app;
  final double size;

  static const _shadow = [BoxShadow(color: Color(0x33000000), blurRadius: 4, offset: Offset(0, 1))];

  @override
  Widget build(BuildContext context) {
    final pictures = ShellAnchorsScope.maybeOf(context)?.pictures;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned.fill(
          child: pictures == null
              ? _blank()
              : ListenableBuilder(
                  listenable: pictures,
                  builder: (context, _) {
                    final image = pictures[window.id];
                    return image == null ? _blank() : _picture(image);
                  },
                ),
        ),
        if (app != null)
          Positioned(
            right: -size * 0.02,
            bottom: 0,
            child: AppIcon(iconName: app!.iconName, size: size * 0.42),
          ),
      ],
    );
  }

  Widget _picture(ui.Image image) {
    final radius = BorderRadius.circular(size * 0.05);
    return Center(
      child: Padding(
        padding: EdgeInsets.all(size * 0.04),
        child: AspectRatio(
          aspectRatio: image.width / image.height,
          child: DecoratedBox(
            decoration: BoxDecoration(borderRadius: radius, boxShadow: _shadow),
            child: ClipRRect(
              borderRadius: radius,
              child: RawImage(image: image, fit: BoxFit.fill, filterQuality: FilterQuality.medium),
            ),
          ),
        ),
      ),
    );
  }

  /// Minimized before anybody saw it.
  Widget _blank() => Padding(
        padding: EdgeInsets.symmetric(horizontal: size * 0.04, vertical: size * 0.14),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: const Color(0xFFF7F7F9),
            borderRadius: BorderRadius.circular(size * 0.12),
            boxShadow: _shadow,
          ),
          child: Align(
            alignment: Alignment.topLeft,
            child: Padding(
              padding: EdgeInsets.all(size * 0.06),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final c in const [Color(0xFFFF5F57), Color(0xFFFEBC2E), Color(0xFF28C840)])
                    Padding(
                      padding: EdgeInsets.only(right: size * 0.03),
                      child: Container(
                        width: size * 0.07,
                        height: size * 0.07,
                        decoration: BoxDecoration(color: c, shape: BoxShape.circle),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
}

class _DockLabel extends StatelessWidget {
  const _DockLabel({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final glass = GlassSettings.of(context);
    return GlassSurface(
      borderRadius: BorderRadius.circular(9),
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 4),
      elevation: 0.5,
      child: Text(
        text,
        maxLines: 1,
        style: KlaraTokens.text.copyWith(
          fontSize: 13,
          color: glass.dark ? const Color(0xEBFFFFFF) : const Color(0xE0000000),
        ),
      ),
    );
  }
}
