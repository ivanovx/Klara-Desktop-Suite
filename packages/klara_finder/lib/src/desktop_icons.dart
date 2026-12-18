import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:klara_core/klara_core.dart';
import 'package:klara_ui/klara_ui.dart';

import 'finder_service.dart';
import 'finder_view.dart';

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
  bool _itemHit = false;

  // Icon drag.
  Offset? _dragDelta;
  bool _dragging = false;

  // Marquee.
  Offset? _marqueeStart;
  Rect? _marquee;
  Set<String> _marqueeBase = const {};

  DesktopModel get desktop => widget.service.desktop;

  bool get _cmd => HardwareKeyboard.instance.isControlPressed || HardwareKeyboard.instance.isMetaPressed;

  void _iconDown(FileEntry e, PointerDownEvent ev) {
    _itemHit = true;
    widget.service.activateDesktop();
    if (ev.buttons == kSecondaryButton) {
      if (!desktop.selection.contains(e)) desktop.select([e]);
      return;
    }
    if (_clicks.isDouble(e.path, ev)) {
      widget.service.openEntry(e, siblings: desktop.entries);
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
    widget.service.activateDesktop();
    if (!_cmd) desktop.clearSelection();
    if (ev.buttons == kSecondaryButton) _contextMenu(ev.position);
  }

  Future<void> _contextMenu(Offset global) async {
    final handle = showGlassMenu(
      context: context,
      anchor: global,
      items: const [
        MenuAction('new_folder', 'New Folder', enabled: false),
        MenuDivider(),
        MenuAction('show_desktop', 'Show Desktop in Finder'),
        MenuAction('clean_up', 'Clean Up'),
        MenuDivider(),
        MenuAction('wallpaper', 'Change Wallpaper…', enabled: false),
      ],
    );
    final a = await handle.result;
    switch (a?.id) {
      case 'show_desktop':
        widget.service.openPlace(Place.desktop);
      case 'clean_up':
        desktop.cleanUp();
    }
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, c) {
      final area = widget.padding.deflateRect(Offset.zero & c.biggest).deflate(8);
      final grid = DesktopGrid(area);
      return ListenableBuilder(
        listenable: Listenable.merge([desktop, widget.service]),
        builder: (context, _) {
          final pos = grid.layout(desktop.entries, desktop.positions);
          final focused = widget.service.desktopActive;
          return Listener(
            behavior: HitTestBehavior.opaque,
            onPointerDown: _backgroundDown,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onPanStart: (d) {
                if (_dragging) return;
                _marqueeStart = d.localPosition;
                _marqueeBase = _cmd ? {...desktop.selection.paths} : const {};
              },
              onPanUpdate: (d) {
                final start = _marqueeStart;
                if (start == null) return;
                final r = Rect.fromPoints(start, d.localPosition);
                final hits = [
                  for (final e in desktop.entries)
                    if ((pos[e.path]! & grid.cell).deflate(10).overlaps(r)) e,
                ];
                desktop.selection.paths
                  ..clear()
                  ..addAll(_marqueeBase);
                desktop.select(hits, add: true);
                setState(() => _marquee = r);
              },
              onPanEnd: (_) => setState(() {
                _marqueeStart = null;
                _marquee = null;
              }),
              child: Stack(
                children: [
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
    final offset = selected && _dragDelta != null ? _dragDelta! : Offset.zero;
    return AnimatedPositioned(
      key: ValueKey(e.path),
      // Follow the pointer 1:1 while dragging; glide into the grid otherwise.
      duration: _dragging ? Duration.zero : KlaraTokens.medium,
      curve: Curves.easeOutCubic,
      left: at.dx + offset.dx,
      top: at.dy + offset.dy,
      width: grid.cell.width,
      height: grid.cell.height,
      child: Listener(
        onPointerDown: (ev) => _iconDown(e, ev),
        child: GestureDetector(
          onPanStart: (_) => setState(() {
            _dragging = true;
            _dragDelta = Offset.zero;
          }),
          onPanUpdate: (d) => setState(() => _dragDelta = (_dragDelta ?? Offset.zero) + d.delta),
          onPanEnd: (_) => _drop(grid),
          onPanCancel: () => setState(() {
            _dragging = false;
            _dragDelta = null;
          }),
          child: Opacity(
            opacity: selected && _dragging ? 0.8 : 1,
            child: IconTile(entry: e, selected: selected, focused: focused, iconSize: 60, onWallpaper: true),
          ),
        ),
      ),
    );
  }

  void _drop(DesktopGrid grid) {
    final delta = _dragDelta ?? Offset.zero;
    final pos = grid.layout(desktop.entries, desktop.positions);
    setState(() {
      _dragDelta = null;
      _dragging = false;
    });
    desktop.placeAll({
      for (final e in desktop.selectedEntries) e.path: grid.snap(pos[e.path]! + delta),
    });
  }
}
