import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:klara_core/klara_core.dart';
import 'package:klara_ui/klara_ui.dart';

import 'finder_service.dart';
import 'finder_view.dart';
import 'interactions.dart';

/// Grid geometry of the desktop: icons fill columns from the top-right
/// corner downwards, then leftwards (like macOS).
class DesktopGrid {
  const DesktopGrid(this.area, {this.cell = const Size(100, 104)});

  final Rect area;
  final Size cell;

  int get rows => math.max(1, (area.height / cell.height).floor());
  int get columns => math.max(1, (area.width / cell.width).floor());

  /// Top-left of cell (column from the right, row from the top).
  Offset cellOrigin(int col, int row) => Offset(area.right - (col + 1) * cell.width, area.top + row * cell.height);

  Offset slot(int index) => cellOrigin(index ~/ rows, index % rows);

  /// Nearest cell to a free position.
  Offset snap(Offset topLeft) {
    final col = ((area.right - topLeft.dx - cell.width) / cell.width).round().clamp(0, columns - 1);
    final row = ((topLeft.dy - area.top) / cell.height).round().clamp(0, rows - 1);
    return cellOrigin(col, row);
  }

  /// Where every entry is drawn: dragged ones where they were dropped, the
  /// rest in the first free slots.
  Map<String, Offset> layout(List<FileEntry> entries, Map<String, Offset> positions) {
    final out = <String, Offset>{};
    final taken = <Offset>{};
    for (final e in entries) {
      final p = positions[e.path];
      if (p != null) {
        out[e.path] = p;
        taken.add(p);
      }
    }
    var k = 0;
    for (final e in entries) {
      if (out.containsKey(e.path)) continue;
      Offset s;
      do {
        s = slot(k++);
      } while (taken.contains(s) && k < 10000);
      out[e.path] = s;
    }
    return out;
  }
}

/// The live desktop: icons of the Desktop folder on the wallpaper.
///
/// Click selects (⌘ toggles, ⇧ extends), drag moves icons (snapped to the
/// grid), dragging on empty space draws a selection rectangle, double-click
/// opens a folder in Finder or a file in Quick Look. Clicking the empty
/// desktop makes Finder the active app.
class DesktopIcons extends StatefulWidget {
  const DesktopIcons({super.key, required this.service, required this.padding});

  final FinderService service;

  /// Space kept free (Pane on top, Dock at the bottom).
  final EdgeInsets padding;

  @override
  State<DesktopIcons> createState() => _DesktopIconsState();
}

class _DesktopIconsState extends State<DesktopIcons> {
  final ClickTracker _clicks = ClickTracker();
  final GlobalKey _area = GlobalKey();
  bool _itemHit = false;

  /// Icon grabbed by the current drag (its position anchors the group).
  String? _dragged;

  // Marquee (raw pointer events: never competes with icon drags).
  Offset? _marqueeStart;
  Rect? _marquee;
  Set<String> _marqueeBase = const {};

  DesktopModel get desktop => widget.service.desktop;
  FinderService get service => widget.service;

  bool get _cmd => HardwareKeyboard.instance.isControlPressed || HardwareKeyboard.instance.isMetaPressed;

  void _iconDown(FileEntry e, PointerDownEvent ev) {
    _itemHit = true;
    service.activateDesktop();
    if (desktop.renaming != null && desktop.renaming != e.path) desktop.endRename();
    if (ev.buttons == kSecondaryButton) {
      if (!desktop.selection.contains(e)) desktop.select([e]);
      showFinderContextMenu(
        context: context,
        service: service,
        global: ev.position,
        sel: desktop.selectedEntries,
        dir: desktop.path,
      );
      return;
    }
    if (ev.buttons != kPrimaryButton) return;
    if (_clicks.isDouble(e.path, ev)) {
      service.openEntry(e, siblings: desktop.entries);
      return;
    }
    // Clicking an already selected icon keeps the group (for dragging).
    if (desktop.selection.contains(e) && !_cmd && !HardwareKeyboard.instance.isShiftPressed) return;
    desktop.click(e, toggle: _cmd, range: HardwareKeyboard.instance.isShiftPressed);
  }

  void _backgroundDown(PointerDownEvent ev) {
    if (_itemHit) {
      _itemHit = false;
      return;
    }
    service.activateDesktop();
    desktop.endRename();
    if (!_cmd) desktop.clearSelection();
    if (ev.buttons == kSecondaryButton) {
      showFinderContextMenu(context: context, service: service, global: ev.position, sel: const [], dir: desktop.path, onDesktop: true);
      return;
    }
    if (ev.buttons == kPrimaryButton) {
      _marqueeStart = ev.localPosition;
      _marqueeBase = _cmd ? {...desktop.selection.paths} : const {};
    }
  }

  void _backgroundMove(PointerMoveEvent ev, Map<String, Offset> pos, DesktopGrid grid) {
    final start = _marqueeStart;
    if (start == null || (ev.localPosition - start).distance < 3 && _marquee == null) return;
    final r = Rect.fromPoints(start, ev.localPosition);
    final hits = [
      for (final e in desktop.entries)
        if ((pos[e.path]! & grid.cell).deflate(10).overlaps(r)) e,
    ];
    desktop.selection.paths
      ..clear()
      ..addAll(_marqueeBase);
    desktop.select(hits, add: true);
    setState(() => _marquee = r);
  }

  void _backgroundUp(PointerEvent _) {
    if (_marqueeStart == null && _marquee == null) return;
    setState(() {
      _marqueeStart = null;
      _marquee = null;
    });
  }

  Offset _toLocal(Offset global) {
    final box = _area.currentContext?.findRenderObject() as RenderBox?;
    return box == null ? global : box.globalToLocal(global);
  }

  /// A drop on the empty desktop: our own icons move on the grid; files
  /// from elsewhere move into the Desktop folder at the drop point.
  bool _dropOnDesktop(DragTargetDetails<FileDrag> d, DesktopGrid grid, Map<String, Offset> pos) {
    final local = _toLocal(d.offset);
    if (d.data.source == desktop.path && !optionHeld) {
      final anchor = _dragged != null ? pos[_dragged!] : null;
      if (anchor == null) return true;
      final delta = local - anchor;
      desktop.placeAll({
        for (final p in d.data.paths)
          if (pos[p] != null) p: grid.snap(pos[p]! + delta),
      });
      return true;
    }
    // Pre-place where the new items will appear.
    var at = local - const Offset(50, 40);
    for (final p in d.data.paths) {
      desktop.positions['${desktop.path}/${service.files.nameOf(p)}'] = grid.snap(at);
      at += Offset(0, grid.cell.height);
    }
    return false; // let the target move / copy the files
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, c) {
      final area = widget.padding.deflateRect(Offset.zero & c.biggest).deflate(8);
      final grid = DesktopGrid(area);
      return ListenableBuilder(
        listenable: Listenable.merge([desktop, service]),
        builder: (context, _) {
          final pos = grid.layout(desktop.entries, desktop.positions);
          final focused = service.desktopActive;
          return FolderDropTarget(
            service: service,
            dir: desktop.path,
            onDropHere: (d) => _dropOnDesktop(d, grid, pos),
            builder: (context, hover) => Listener(
              key: _area,
              behavior: HitTestBehavior.opaque,
              onPointerDown: _backgroundDown,
              onPointerMove: (ev) => _backgroundMove(ev, pos, grid),
              onPointerUp: _backgroundUp,
              onPointerCancel: _backgroundUp,
              child: Stack(
                children: [
                  const Positioned.fill(child: SizedBox.expand()),
                  for (final e in desktop.entries) _icon(e, grid, pos[e.path]!, focused),
                  if (_marquee != null)
                    Positioned.fromRect(
                      rect: _marquee!,
                      child: IgnorePointer(
                        child: Container(
                          decoration: BoxDecoration(
                            color: const Color(0x33FFFFFF),
                            border: Border.all(color: const Color(0xCCFFFFFF), width: 1),
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      );
    });
  }

  Widget _icon(FileEntry e, DesktopGrid grid, Offset at, bool focused) {
    final selected = desktop.selection.contains(e);
    final renaming = desktop.renaming == e.path;
    Widget tile(bool hover) => IconTile(
          entry: e,
          selected: selected || hover,
          focused: focused || hover,
          iconSize: 60,
          onWallpaper: true,
          nameEditor: renaming
              ? RenameField(
                  entry: e,
                  onCommit: (n) async {
                    final ok = await service.rename(e, n);
                    if (ok) desktop.endRename();
                    return ok;
                  },
                  onCancel: desktop.endRename,
                )
              : null,
        );
    Widget child = Listener(onPointerDown: (ev) => _iconDown(e, ev), child: tile(false));
    if (!renaming) {
      child = FileDraggable(
        entry: e,
        selection: () => desktop.selectedEntries,
        source: desktop.path,
        onDragStarted: () => _dragged = e.path,
        onDragEnd: (_) => _dragged = null,
        feedback: SizedBox(
          width: grid.cell.width,
          height: grid.cell.height,
          child: Opacity(opacity: 0.8, child: IconTile(entry: e, selected: true, focused: true, iconSize: 60, onWallpaper: true)),
        ),
        child: child,
      );
    }
    if (e.isDir) {
      final inner = child;
      child = FolderDropTarget(
        service: service,
        dir: e.path,
        builder: (context, hover) => hover ? Listener(onPointerDown: (ev) => _iconDown(e, ev), child: tile(true)) : inner,
      );
    }
    return AnimatedPositioned(
      key: ValueKey(e.path),
      duration: KlaraTokens.medium,
      curve: Curves.easeOutCubic,
      left: at.dx,
      top: at.dy,
      width: grid.cell.width,
      height: grid.cell.height,
      child: child,
    );
  }
}
