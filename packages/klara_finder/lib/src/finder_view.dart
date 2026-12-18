import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:klara_core/klara_core.dart';
import 'package:klara_ui/klara_ui.dart';

import 'file_icon.dart';
import 'finder_service.dart';
import 'finder_state.dart';
import 'quick_look.dart';

const _selectedBg = KlaraTokens.accent;
const _inactiveSelBg = Color(0x1F000000);

/// Click helper: selection on pointer-down (no tap delay) and our own
/// double-click detection, so single clicks never wait for a double-tap.
class ClickTracker {
  Object? _last;
  Duration _lastTime = Duration.zero;
  Offset _lastPos = Offset.zero;

  /// Returns true when this down event completes a double click on [item].
  bool isDouble(Object item, PointerDownEvent e) {
    final dbl = _last == item &&
        e.timeStamp - _lastTime < const Duration(milliseconds: 450) &&
        (e.position - _lastPos).distance < 6;
    _last = dbl ? null : item;
    _lastTime = e.timeStamp;
    _lastPos = e.position;
    return dbl;
  }
}

bool get _cmd => HardwareKeyboard.instance.isControlPressed || HardwareKeyboard.instance.isMetaPressed;
bool get _shift => HardwareKeyboard.instance.isShiftPressed;

/// Body of a Finder window: sidebar, toolbar, the current view and the
/// path bar.
class FinderView extends StatefulWidget {
  const FinderView({super.key, required this.service, required this.window, required this.focused});

  final FinderService service;
  final ShellWindow window;
  final bool focused;

  @override
  State<FinderView> createState() => _FinderViewState();
}

class _FinderViewState extends State<FinderView> {
  final ClickTracker _clicks = ClickTracker();

  /// Set by an item's pointer-down so the background's (which runs after,
  /// being an ancestor) knows not to clear the selection.
  bool _itemHit = false;

  FinderService get service => widget.service;
  FinderWindowState get state => service.stateFor(widget.window.id);

  void _itemDown(FileEntry e, PointerDownEvent ev, {int? column}) {
    _itemHit = true;
    if (ev.buttons != kPrimaryButton) return;
    final s = state;
    if (_clicks.isDouble(e.path, ev)) {
      service.openEntry(e, from: s, siblings: s.entries);
      return;
    }
    if (column != null) {
      s.columnSelect(column, e);
    } else {
      s.click(e, toggle: _cmd, range: _shift);
    }
  }

  void _backgroundDown(PointerDownEvent ev) {
    service.windowFocused();
    if (_itemHit) {
      _itemHit = false;
      return;
    }
  }

  void _emptyDown(PointerDownEvent ev) {
    if (!_itemHit) state.clearSelection();
  }

  @override
  Widget build(BuildContext context) {
    final s = state;
    return Listener(
      onPointerDown: _backgroundDown,
      child: ListenableBuilder(
        listenable: s,
        builder: (context, _) {
          final content = Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _Toolbar(service: service, state: s, window: widget.window, focused: widget.focused),
              Container(height: 1, color: const Color(0x14000000)),
              Expanded(child: ClipRect(child: _buildView(s))),
              _PathBar(service: service, state: s),
            ],
          );
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AnimatedSize(
                duration: KlaraTokens.medium,
                curve: Curves.easeOutCubic,
                alignment: Alignment.centerLeft,
                child: s.sidebar
                    ? _Sidebar(service: service, state: s, window: widget.window, focused: widget.focused)
                    : const SizedBox(width: 0),
              ),
              Expanded(child: content),
            ],
          );
        },
      ),
    );
  }

  Widget _buildView(FinderWindowState s) {
    if (s.mode != FinderViewMode.columns && s.entries.isEmpty) {
      return Listener(
        onPointerDown: _emptyDown,
        behavior: HitTestBehavior.opaque,
        child: Center(
          child: Text(
            s.loading ? 'Loading…' : 'This folder is empty',
            style: finderText(color: const Color(0x66000000)),
          ),
        ),
      );
    }
    final focused = widget.focused && !service.desktopActive;
    return Listener(
      onPointerDown: _emptyDown,
      behavior: HitTestBehavior.translucent,
      child: switch (s.mode) {
        FinderViewMode.icons => _IconsView(state: s, focused: focused, onItemDown: _itemDown),
        FinderViewMode.list => _ListView(state: s, focused: focused, onItemDown: _itemDown),
        FinderViewMode.columns => _ColumnsView(state: s, focused: focused, onItemDown: _itemDown),
        FinderViewMode.gallery => _GalleryView(state: s, focused: focused, onItemDown: _itemDown),
      },
    );
  }
}

typedef _ItemDown = void Function(FileEntry e, PointerDownEvent ev, {int? column});

// ── sidebar ──────────────────────────────────────────────────────────────────

class _Sidebar extends StatelessWidget {
  const _Sidebar({required this.service, required this.state, required this.window, required this.focused});

  final FinderService service;
  final FinderWindowState state;
  final ShellWindow window;
  final bool focused;

  static const favourites = [Place.applications, Place.desktop, Place.documents, Place.downloads, Place.home];
  static const media = [Place.pictures, Place.music, Place.videos];

  @override
  Widget build(BuildContext context) {
    final head = finderText(size: 11, weight: FontWeight.w600, color: const Color(0x66000000));
    final current = service.placeFor(state.path);
    Widget row(Place p) => _SidebarRow(
          label: placeLabel(p),
          icon: placeIcon(p),
          selected: current == p,
          onTap: () => state.go(service.files.pathOf(p)),
        );
    return Padding(
      padding: const EdgeInsets.all(8),
      child: GlassSurface(
        borderRadius: BorderRadius.circular(16 - 8),
        elevation: 0,
        tint: const Color(0xFFE9E9EE),
        child: SizedBox(
          width: 180,
          child: ClipRect(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                WindowDragArea(
                  shell: service.shell,
                  window: window,
                  child: Container(
                    height: 40,
                    padding: const EdgeInsets.only(left: 12),
                    alignment: Alignment.centerLeft,
                    child: TrafficLights(focused: focused, shell: service.shell, window: window),
                  ),
                ),
                Expanded(
                  child: ListView(
                    padding: EdgeInsets.zero,
                    children: [
                      Padding(padding: const EdgeInsets.fromLTRB(16, 6, 0, 4), child: Text('Favourites', style: head)),
                      for (final p in favourites) row(p),
                      Padding(padding: const EdgeInsets.fromLTRB(16, 12, 0, 4), child: Text('Media', style: head)),
                      for (final p in media) row(p),
                      Padding(padding: const EdgeInsets.fromLTRB(16, 12, 0, 4), child: Text('Locations', style: head)),
                      row(Place.trash),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SidebarRow extends StatefulWidget {
  const _SidebarRow({required this.label, required this.icon, required this.selected, required this.onTap});

  final String label;
  final String icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_SidebarRow> createState() => _SidebarRowState();
}

class _SidebarRowState extends State<_SidebarRow> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: Container(
          height: 28,
          margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
          padding: const EdgeInsets.symmetric(horizontal: 8),
          decoration: BoxDecoration(
            color: widget.selected ? const Color(0x1F000000) : (_hover ? const Color(0x0D000000) : null),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(children: [
            AppIcon(iconName: widget.icon, size: 16),
            const SizedBox(width: 8),
            Flexible(child: Text(widget.label, style: finderText(), overflow: TextOverflow.ellipsis)),
          ]),
        ),
      ),
    );
  }
}

// ── toolbar ──────────────────────────────────────────────────────────────────

class _Toolbar extends StatelessWidget {
  const _Toolbar({required this.service, required this.state, required this.window, required this.focused});

  final FinderService service;
  final FinderWindowState state;
  final ShellWindow window;
  final bool focused;

  @override
  Widget build(BuildContext context) {
    final s = state;
    return WindowDragArea(
      shell: service.shell,
      window: window,
      child: Container(
        height: 52,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Row(
          children: [
            if (!s.sidebar) ...[
              TrafficLights(focused: focused, shell: service.shell, window: window),
              const SizedBox(width: 10),
            ],
            _ToolButton(glyph: Glyph.back, enabled: s.canGoBack, onTap: s.goBack, tooltip: 'Back'),
            _ToolButton(glyph: Glyph.forward, enabled: s.canGoForward, onTap: s.goForward, tooltip: 'Forward'),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                service.titleFor(s.path),
                overflow: TextOverflow.ellipsis,
                style: finderText(
                  size: 15,
                  weight: FontWeight.w700,
                  color: focused ? const Color(0xE0000000) : const Color(0x66000000),
                ),
              ),
            ),
            _ViewSwitcher(state: s),
          ],
        ),
      ),
    );
  }
}

class _ToolButton extends StatefulWidget {
  const _ToolButton({required this.glyph, required this.enabled, required this.onTap, this.tooltip, this.selected = false});

  final Glyph glyph;
  final bool enabled;
  final bool selected;
  final VoidCallback onTap;
  final String? tooltip;

  @override
  State<_ToolButton> createState() => _ToolButtonState();
}

class _ToolButtonState extends State<_ToolButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final color = widget.enabled ? const Color(0xB3000000) : const Color(0x33000000);
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: widget.enabled ? widget.onTap : null,
        child: Container(
          width: 30,
          height: 28,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: widget.selected
                ? const Color(0x1F000000)
                : (_hover && widget.enabled ? const Color(0x0F000000) : null),
            borderRadius: BorderRadius.circular(7),
          ),
          child: GlyphIcon(widget.glyph, size: 15, color: color),
        ),
      ),
    );
  }
}

class _ViewSwitcher extends StatelessWidget {
  const _ViewSwitcher({required this.state});

  final FinderWindowState state;

  @override
  Widget build(BuildContext context) {
    Widget b(FinderViewMode m, Glyph g) =>
        _ToolButton(glyph: g, enabled: true, selected: state.mode == m, onTap: () => state.setMode(m));
    return Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(color: const Color(0x0A000000), borderRadius: BorderRadius.circular(9)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        b(FinderViewMode.icons, Glyph.icons),
        b(FinderViewMode.list, Glyph.list),
        b(FinderViewMode.columns, Glyph.columns),
        b(FinderViewMode.gallery, Glyph.gallery),
      ]),
    );
  }
}

// ── path bar ─────────────────────────────────────────────────────────────────

class _PathBar extends StatelessWidget {
  const _PathBar({required this.service, required this.state});

  final FinderService service;
  final FinderWindowState state;

  @override
  Widget build(BuildContext context) {
    final crumbs = service.files.ancestors(state.path);
    final n = state.entries.length;
    final sel = state.selection.paths.length;
    final small = finderText(size: 11.5, color: const Color(0x99000000));
    return Container(
      height: 26,
      decoration: const BoxDecoration(border: Border(top: BorderSide(color: Color(0x14000000)))),
      padding: const EdgeInsets.symmetric(horizontal: 10),
      child: Row(
        children: [
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              reverse: true,
              child: Row(children: [
                for (var i = 0; i < crumbs.length; i++) ...[
                  if (i > 0) const Padding(padding: EdgeInsets.symmetric(horizontal: 2), child: GlyphIcon(Glyph.chevron, size: 10)),
                  GestureDetector(
                    onTap: () => state.go(crumbs[i]),
                    child: Row(children: [
                      AppIcon(iconName: i == 0 ? 'drive-harddisk' : iconNameFor(FileEntry(path: crumbs[i], name: service.files.nameOf(crumbs[i]), isDir: true)), size: 13),
                      const SizedBox(width: 3),
                      Text(i == 0 ? 'Disk' : service.titleFor(crumbs[i]), style: small),
                    ]),
                  ),
                ],
              ]),
            ),
          ),
          const SizedBox(width: 12),
          Text(sel > 0 ? '$sel of $n selected' : '$n items', style: small),
        ],
      ),
    );
  }
}

// ── Icons ────────────────────────────────────────────────────────────────────

class _IconsView extends StatelessWidget {
  const _IconsView({required this.state, required this.focused, required this.onItemDown});

  final FinderWindowState state;
  final bool focused;
  final _ItemDown onItemDown;

  static const cell = Size(100, 104);

  @override
  Widget build(BuildContext context) {
    final entries = state.entries;
    return LayoutBuilder(builder: (context, c) {
      final cols = math.max(1, ((c.maxWidth - 24) / cell.width).floor());
      state.gridColumns = cols;
      return GridView.builder(
        padding: const EdgeInsets.all(12),
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: cols, mainAxisExtent: cell.height),
        itemCount: entries.length,
        itemBuilder: (context, i) {
          final e = entries[i];
          return Listener(
            onPointerDown: (ev) => onItemDown(e, ev),
            child: IconTile(entry: e, selected: state.selection.contains(e), focused: focused),
          );
        },
      );
    });
  }
}

/// Icon + label tile used by the Icons view and the desktop.
class IconTile extends StatelessWidget {
  const IconTile({
    super.key,
    required this.entry,
    required this.selected,
    required this.focused,
    this.iconSize = 56,
    this.onWallpaper = false,
  });

  final FileEntry entry;
  final bool selected;
  final bool focused;
  final double iconSize;
  final bool onWallpaper;

  @override
  Widget build(BuildContext context) {
    final labelBg = selected ? (focused ? _selectedBg : const Color(0x66000000)) : null;
    final labelColor = selected || onWallpaper ? const Color(0xFFFFFFFF) : const Color(0xE0000000);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          padding: const EdgeInsets.all(4),
          decoration: BoxDecoration(
            color: selected ? const Color(0x2E000000) : null,
            borderRadius: BorderRadius.circular(8),
          ),
          child: FileIcon(entry: entry, size: iconSize),
        ),
        const SizedBox(height: 3),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
          constraints: const BoxConstraints(maxWidth: 94),
          decoration: BoxDecoration(color: labelBg, borderRadius: BorderRadius.circular(5)),
          child: Text(
            entry.name,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: finderText(size: 12, color: labelColor).copyWith(
              shadows: onWallpaper && !selected ? KlaraTokens.textOnWallpaperShadow : null,
              fontWeight: onWallpaper ? FontWeight.w500 : FontWeight.w400,
            ),
          ),
        ),
      ],
    );
  }
}

// ── List ─────────────────────────────────────────────────────────────────────

class _ListView extends StatelessWidget {
  const _ListView({required this.state, required this.focused, required this.onItemDown});

  final FinderWindowState state;
  final bool focused;
  final _ItemDown onItemDown;

  static const rowH = 26.0;

  @override
  Widget build(BuildContext context) {
    final entries = state.entries;
    Widget header(String label, FinderSort sort, {double? width, TextAlign align = TextAlign.left}) {
      final active = state.sort == sort;
      final text = GestureDetector(
        onTap: () => state.setSort(sort),
        behavior: HitTestBehavior.opaque,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Text(
            active ? '$label ${state.ascending ? '▴' : '▾'}' : label,
            textAlign: align,
            style: finderText(size: 11.5, weight: active ? FontWeight.w600 : FontWeight.w500, color: const Color(0x99000000)),
          ),
        ),
      );
      return width == null ? Expanded(child: text) : SizedBox(width: width, child: text);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          height: 26,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: Color(0x14000000)))),
          child: Row(children: [
            const SizedBox(width: 26),
            header('Name', FinderSort.name),
            header('Date Modified', FinderSort.modified, width: 170),
            header('Size', FinderSort.size, width: 84, align: TextAlign.right),
            header('Kind', FinderSort.kind, width: 150),
          ]),
        ),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            itemExtent: rowH,
            itemCount: entries.length,
            itemBuilder: (context, i) {
              final e = entries[i];
              final sel = state.selection.contains(e);
              final fg = sel && focused ? const Color(0xFFFFFFFF) : const Color(0xE0000000);
              final dim = sel && focused ? const Color(0xD9FFFFFF) : const Color(0x8C000000);
              return Listener(
                onPointerDown: (ev) => onItemDown(e, ev),
                child: Container(
                  decoration: BoxDecoration(
                    color: sel ? (focused ? _selectedBg : _inactiveSelBg) : (i.isOdd ? const Color(0x08000000) : null),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Row(children: [
                    const SizedBox(width: 6),
                    FileIcon(entry: e, size: 18, thumbnail: false),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: Text(e.name, overflow: TextOverflow.ellipsis, style: finderText(color: fg)),
                      ),
                    ),
                    SizedBox(
                      width: 170,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: Text(formatDate(e.modified), overflow: TextOverflow.ellipsis, style: finderText(size: 12, color: dim)),
                      ),
                    ),
                    SizedBox(
                      width: 84,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: Text(e.isDir ? '--' : formatSize(e.size), textAlign: TextAlign.right, style: finderText(size: 12, color: dim)),
                      ),
                    ),
                    SizedBox(
                      width: 150,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: Text(kindLabel(e), overflow: TextOverflow.ellipsis, style: finderText(size: 12, color: dim)),
                      ),
                    ),
                  ]),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

// ── Columns ──────────────────────────────────────────────────────────────────

class _ColumnsView extends StatefulWidget {
  const _ColumnsView({required this.state, required this.focused, required this.onItemDown});

  final FinderWindowState state;
  final bool focused;
  final _ItemDown onItemDown;

  @override
  State<_ColumnsView> createState() => _ColumnsViewState();
}

class _ColumnsViewState extends State<_ColumnsView> {
  final ScrollController _scroll = ScrollController();
  int _lastCount = 0;

  static const colWidth = 230.0;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.state;
    final cols = s.columns;
    final sel = s.selectedEntries;
    final preview = sel.length == 1 && !sel.single.isDir ? sel.single : null;
    final count = cols.length + (preview != null ? 1 : 0);
    if (count != _lastCount) {
      _lastCount = count;
      // Keep the newest column in view.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scroll.hasClients) {
          _scroll.animateTo(_scroll.position.maxScrollExtent, duration: KlaraTokens.medium, curve: Curves.easeOutCubic);
        }
      });
    }
    // The column holding the deepest selection is the "active" one.
    var active = 0;
    for (var i = 0; i < cols.length; i++) {
      if (s.listOf(cols[i]).any(s.selection.contains)) active = i;
    }
    return ListView(
      controller: _scroll,
      scrollDirection: Axis.horizontal,
      children: [
        for (var i = 0; i < cols.length; i++)
          Container(
            width: colWidth,
            decoration: const BoxDecoration(border: Border(right: BorderSide(color: Color(0x14000000)))),
            child: _column(s, i, cols[i], active),
          ),
        if (preview != null)
          SizedBox(width: math.max(colWidth * 1.3, 280), child: _PreviewColumn(entry: preview)),
      ],
    );
  }

  Widget _column(FinderWindowState s, int index, String path, int active) {
    final entries = s.listOf(path);
    if (entries.isEmpty) {
      return Center(
        child: Text(s.isLoading(path) ? 'Loading…' : 'Empty', style: finderText(size: 12, color: const Color(0x66000000))),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.all(6),
      itemExtent: 24,
      itemCount: entries.length,
      itemBuilder: (context, i) {
        final e = entries[i];
        final sel = s.selection.contains(e) || (index + 1 < s.columns.length && s.columns[index + 1] == e.path);
        final strong = sel && widget.focused && index == active;
        final fg = strong ? const Color(0xFFFFFFFF) : const Color(0xE0000000);
        return Listener(
          onPointerDown: (ev) => widget.onItemDown(e, ev, column: index),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            decoration: BoxDecoration(
              color: sel ? (strong ? _selectedBg : _inactiveSelBg) : null,
              borderRadius: BorderRadius.circular(5),
            ),
            child: Row(children: [
              FileIcon(entry: e, size: 16, thumbnail: false),
              const SizedBox(width: 6),
              Expanded(child: Text(e.name, overflow: TextOverflow.ellipsis, style: finderText(size: 12.5, color: fg))),
              if (e.isDir) GlyphIcon(Glyph.chevron, size: 10, color: strong ? const Color(0xFFFFFFFF) : const Color(0x80000000)),
            ]),
          ),
        );
      },
    );
  }
}

class _PreviewColumn extends StatelessWidget {
  const _PreviewColumn({required this.entry});

  final FileEntry entry;

  @override
  Widget build(BuildContext context) {
    final dim = finderText(size: 11.5, color: const Color(0x8C000000));
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        children: [
          Expanded(child: FilePreview(entry: entry, compact: true)),
          const SizedBox(height: 10),
          Text(entry.name, textAlign: TextAlign.center, style: finderText(weight: FontWeight.w600)),
          const SizedBox(height: 2),
          Text('${kindLabel(entry)} · ${formatSize(entry.size)}', style: dim),
          Text('Modified ${formatDate(entry.modified)}', style: dim),
        ],
      ),
    );
  }
}

// ── Gallery ──────────────────────────────────────────────────────────────────

class _GalleryView extends StatefulWidget {
  const _GalleryView({required this.state, required this.focused, required this.onItemDown});

  final FinderWindowState state;
  final bool focused;
  final _ItemDown onItemDown;

  @override
  State<_GalleryView> createState() => _GalleryViewState();
}

class _GalleryViewState extends State<_GalleryView> {
  final ScrollController _strip = ScrollController();
  String? _lastShown;

  static const thumb = 68.0;

  @override
  void dispose() {
    _strip.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.state;
    final entries = s.entries;
    final sel = s.selectedEntries;
    final current = sel.isNotEmpty ? sel.last : (entries.isNotEmpty ? entries.first : null);
    if (current != null && current.path != _lastShown) {
      _lastShown = current.path;
      final i = entries.indexOf(current);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_strip.hasClients || i < 0) return;
        final vw = _strip.position.viewportDimension;
        final target = (i * (thumb + 8) - vw / 2 + thumb / 2).clamp(0.0, _strip.position.maxScrollExtent);
        _strip.animateTo(target, duration: KlaraTokens.medium, curve: Curves.easeOutCubic);
      });
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: current == null
              ? const SizedBox()
              : Padding(
                  padding: const EdgeInsets.fromLTRB(24, 20, 24, 8),
                  child: Column(children: [
                    Expanded(
                      child: AnimatedSwitcher(
                        duration: KlaraTokens.fast,
                        child: FilePreview(key: ValueKey(current.path), entry: current),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(current.name, style: finderText(weight: FontWeight.w600)),
                    Text(
                      '${kindLabel(current)}${current.isDir ? '' : ' · ${formatSize(current.size)}'} · ${formatDate(current.modified)}',
                      style: finderText(size: 11.5, color: const Color(0x8C000000)),
                    ),
                  ]),
                ),
        ),
        SizedBox(
          height: thumb + 20,
          child: ListView.separated(
            controller: _strip,
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            itemCount: entries.length,
            separatorBuilder: (_, _) => const SizedBox(width: 8),
            itemBuilder: (context, i) {
              final e = entries[i];
              final selected = s.selection.contains(e);
              return Listener(
                onPointerDown: (ev) => widget.onItemDown(e, ev),
                child: Container(
                  width: thumb,
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: selected ? (widget.focused ? _selectedBg : const Color(0x66000000)) : const Color(0x00000000),
                      width: 2.5,
                    ),
                  ),
                  child: FileIcon(entry: e, size: thumb - 13),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}
