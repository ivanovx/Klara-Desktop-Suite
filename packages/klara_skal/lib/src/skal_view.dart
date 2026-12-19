import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:klara_core/klara_core.dart';
import 'package:klara_ui/klara_ui.dart';
import 'package:klara_vt/klara_vt.dart';

import 'profile.dart';
import 'search.dart';
import 'service.dart';
import 'session.dart';
import 'settings_sheet.dart';

/// Characters are drawn in a font Skal brings along, so a terminal has one
/// on every computer.
TerminalStyle skalTextStyle(double size) => TerminalStyle(
      fontSize: size,
      height: 1.2,
      fontFamily: 'packages/klara_skal/Skal Mono',
      fontFamilyFallback: const ['Noto Sans Mono CJK SC', 'Noto Color Emoji', 'Noto Sans Symbols2', 'monospace', 'sans-serif'],
    );

/// A window of Skal: title, tabs, panes.
class SkalView extends StatefulWidget {
  const SkalView({super.key, required this.service, required this.window, this.focused = true, this.openUrl});

  final SkalService service;
  final ShellWindow window;
  final bool focused;

  /// Opens a link somebody clicked with ⌘ or ⌃.
  final void Function(String url)? openUrl;

  @override
  State<SkalView> createState() => _SkalViewState();
}

class _SkalViewState extends State<SkalView> {
  /// Kept for as long as the window is drawn, also while it fades out.
  late final SkalWindow _w = widget.service.windowFor(widget.window.id);
  bool _scheduled = false;

  @override
  void initState() {
    super.initState();
    _w.addListener(_changed);
    widget.service.shell.addListener(_syncFocus);
    _syncFocus();
  }

  @override
  void didUpdateWidget(SkalView old) {
    super.didUpdateWidget(old);
    if (old.focused != widget.focused) _syncFocus();
  }

  @override
  void dispose() {
    widget.service.shell.removeListener(_syncFocus);
    _w.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
    _syncFocus();
  }

  /// The active pane has the keyboard exactly while its window does.
  void _syncFocus() {
    if (_scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!mounted || !widget.service.windows.contains(_w)) return;
      final mine = widget.focused && !widget.service.shell.shellTakesKeyboard;
      final want = mine && !_w.modal;
      for (final s in _w.tab.root.sessions) {
        if (s != _w.active || !want || _w.searching) s.focus.unfocus();
        s.reportFocus(want && s == _w.active);
      }
      final search = _w.search;
      if (search != null && !want) search.focus.unfocus();
      if (want) (_w.searching && search != null ? search.focus : _w.active.focus).requestFocus();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  // ── building ─────────────────────────────────────────────────────────────

  SkalProfile get _profile => widget.service.settings.profile;
  Color get _ink => _profile.dark ? const Color(0xFFFFFFFF) : const Color(0xFF000000);
  Color _over(double alpha) => Color.alphaBlend(_ink.withValues(alpha: alpha), _profile.theme.background);

  @override
  Widget build(BuildContext context) {
    final q = _w.question;
    return Stack(children: [
      Positioned.fill(
        child: ColoredBox(
          color: _profile.theme.background,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            _titleBar(),
            if (_w.tabs.length > 1) _tabBar(),
            Expanded(child: KeyedSubtree(key: ObjectKey(_w.tab), child: _pane(_w.tab.root))),
          ]),
        ),
      ),
      if (_w.search case final s?)
        Positioned(top: _w.tabs.length > 1 ? 76 : 46, right: 14, child: _SearchBar(key: ObjectKey(s), search: s, window: _w, profile: _profile)),
      if (q != null)
        _sheet(KlaraSheet(
          solid: true,
          title: q.programs.length == 1 ? 'Do you want to terminate “${q.programs.single}”?' : 'Do you want to terminate running programs?',
          message: q.programs.length == 1 ? 'Closing will end this program.' : 'Closing will end: ${q.programs.join(', ')}.',
          onCancel: _w.dismissQuestion,
          onSubmit: q.confirm,
          buttons: [
            KlaraButton('Cancel', onTap: _w.dismissQuestion),
            KlaraButton('Terminate', primary: true, onTap: q.confirm),
          ],
        )),
      if (_w.settingsOpen) _sheet(SkalSettingsSheet(settings: widget.service.settings, onDone: _w.closeSettings)),
    ]);
  }

  Widget _sheet(Widget child) => Positioned.fill(
        child: ColoredBox(
          color: const Color(0x66000000),
          child: FocusScope(autofocus: widget.focused, child: Center(child: SingleChildScrollView(child: child))),
        ),
      );

  Widget _titleBar() {
    final shell = widget.service.shell;
    return SizedBox(
      height: 38,
      child: ColoredBox(
        color: _over(0.07),
        child: Stack(children: [
          Positioned.fill(
            child: WindowDragArea(
              shell: shell,
              window: widget.window,
              child: Container(
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(horizontal: 86),
                color: const Color(0x00000000),
                child: Text(
                  _w.active.windowTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: uiText(weight: FontWeight.w600, color: _ink.withValues(alpha: widget.focused ? 0.8 : 0.4)),
                ),
              ),
            ),
          ),
          Positioned(left: 14, top: 0, bottom: 0, child: Center(child: TrafficLights(focused: widget.focused, shell: shell, window: widget.window))),
          Positioned(right: 8, top: 0, bottom: 0, child: Center(child: _GlyphButton(_Glyph.plus, tip: 'New tab', color: _ink, onTap: () => _w.perform('new_tab')))),
        ]),
      ),
    );
  }

  Widget _tabBar() => SizedBox(
        height: 30,
        child: ColoredBox(
          color: _over(0.07),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(6, 0, 6, 4),
            child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              for (final (i, t) in _w.tabs.indexed)
                Expanded(
                  child: _TabButton(
                    key: ObjectKey(t),
                    title: t.active.title,
                    shown: i == _w.current,
                    bell: t.bell,
                    ink: _ink,
                    fill: i == _w.current ? _over(0.2) : _over(0.1),
                    onTap: () => _w.select(i),
                    onClose: () => _w.closeTab(i),
                  ),
                ),
            ]),
          ),
        ),
      );

  Widget _pane(SkalPane p) => switch (p) {
        PaneLeaf(:final session) => _terminal(session),
        PaneSplit() => LayoutBuilder(builder: (context, box) {
            final across = p.axis == Axis.horizontal;
            final whole = across ? box.maxWidth : box.maxHeight;
            final first = (whole * p.ratio).roundToDouble();
            final grip = MouseRegion(
              cursor: across ? SystemMouseCursors.resizeColumn : SystemMouseCursors.resizeRow,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onPanUpdate: (d) {
                  if (whole < 120) return;
                  final at = whole * p.ratio + (across ? d.delta.dx : d.delta.dy);
                  setState(() => p.ratio = (at / whole).clamp(50 / whole, 1 - 50 / whole));
                },
                onDoubleTap: () => setState(() => p.ratio = 0.5),
              ),
            );
            final line = ColoredBox(color: _over(0.22));
            return Stack(children: across
                ? [
                    Positioned(left: 0, top: 0, bottom: 0, width: first, child: _pane(p.first)),
                    Positioned(left: first + 1, top: 0, bottom: 0, right: 0, child: _pane(p.second)),
                    Positioned(left: first, top: 0, bottom: 0, width: 1, child: line),
                    Positioned(left: first - 4, top: 0, bottom: 0, width: 9, child: grip),
                  ]
                : [
                    Positioned(top: 0, left: 0, right: 0, height: first, child: _pane(p.first)),
                    Positioned(top: first + 1, left: 0, right: 0, bottom: 0, child: _pane(p.second)),
                    Positioned(top: first, left: 0, right: 0, height: 1, child: line),
                    Positioned(top: first - 4, left: 0, right: 0, height: 9, child: grip),
                  ]);
          }),
      };

  Widget _terminal(SkalSession s) {
    final split = _w.tab.root is PaneSplit;
    final settings = widget.service.settings;
    return Listener(
      key: ObjectKey(s),
      onPointerDown: (e) {
        _w.activate(s);
        // Back from the search field.
        _w.searching = false;
        _syncFocus();
        if (e.buttons == kMiddleMouseButton && !(s.view.currentState?.mouseToProgram ?? false)) {
          final text = s.selectedText;
          if (text.isNotEmpty) s.paste(text);
        }
      },
      child: Stack(children: [
        Positioned.fill(
          child: RawScrollbar(
            controller: s.scroll,
            thumbColor: _ink.withValues(alpha: 0.35),
            radius: const Radius.circular(4),
            thickness: 7,
            crossAxisMargin: 2,
            mainAxisMargin: 4,
            child: TerminalView(
              s.terminal,
              key: s.view,
              controller: s.controller,
              scrollController: s.scroll,
              focusNode: s.focus,
              theme: _profile.theme,
              textStyle: skalTextStyle(_w.fontSize),
              textScaler: TextScaler.noScaling,
              cursorType: settings.cursor,
              padding: const EdgeInsets.fromLTRB(10, 6, 10, 8),
              hardwareKeyboardOnly: true,
              shortcuts: const {},
              onKeyEvent: (_, e) => _w.onKey(e),
              onTapUp: (_, cell) {
                final kb = HardwareKeyboard.instance;
                if (!kb.isMetaPressed && !kb.isControlPressed) return;
                final url = linkAt(s.terminal.buffer, cell);
                if (url != null) _open(url);
              },
              onSecondaryTapUp: (d, cell) {
                if (!(s.view.currentState?.mouseToProgram ?? false)) _menu(s, d.globalPosition, cell);
              },
            ),
          ),
        ),
        if (split && s != _w.active) Positioned.fill(child: IgnorePointer(child: ColoredBox(color: _profile.theme.background.withValues(alpha: 0.35)))),
      ]),
    );
  }

  void _open(String url) {
    final f = widget.openUrl;
    if (f != null) return f(url);
    Process.start('xdg-open', [url], mode: ProcessStartMode.detached).then((_) {}, onError: (Object e) => debugPrint('[Skal] $e'));
  }

  Future<void> _menu(SkalSession s, Offset at, CellOffset cell) async {
    final url = linkAt(s.terminal.buffer, cell);
    final picked = await showGlassMenu(
      context: context,
      anchor: at,
      items: [
        if (url != null) ...const [MenuAction('open_url', 'Open Link'), MenuAction('copy_url', 'Copy Link'), MenuDivider()],
        MenuAction('copy', 'Copy', shortcut: '⌘C', enabled: s.selectedText.isNotEmpty),
        const MenuAction('paste', 'Paste', shortcut: '⌘V'),
        const MenuAction('select_all', 'Select All', shortcut: '⌘A'),
        const MenuDivider(),
        const MenuAction('clear', 'Clear to Start', shortcut: '⌘K'),
        const MenuDivider(),
        const MenuAction('split_right', 'Split Right', shortcut: '⌘D'),
        const MenuAction('split_down', 'Split Down', shortcut: '⇧⌘D'),
        const MenuAction('close_pane', 'Close', shortcut: '⌘W'),
        const MenuDivider(),
        const MenuAction('settings', 'Settings…', shortcut: '⌘,'),
      ],
    ).result;
    if (picked == null || !mounted) return;
    switch (picked.id) {
      case 'open_url':
        _open(url!);
      case 'copy_url':
        Clipboard.setData(ClipboardData(text: url!));
      default:
        _w.perform(picked.id);
    }
  }
}

class _TabButton extends StatefulWidget {
  const _TabButton({super.key, required this.title, required this.shown, required this.bell, required this.ink, required this.fill, required this.onTap, required this.onClose});

  final String title;
  final bool shown, bell;
  final Color ink, fill;
  final VoidCallback onTap, onClose;

  @override
  State<_TabButton> createState() => _TabButtonState();
}

class _TabButtonState extends State<_TabButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) => MouseRegion(
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          onTap: widget.onTap,
          onTertiaryTapUp: (_) => widget.onClose(),
          child: Container(
            margin: const EdgeInsets.symmetric(horizontal: 2),
            padding: const EdgeInsets.symmetric(horizontal: 4),
            decoration: BoxDecoration(color: widget.fill, borderRadius: BorderRadius.circular(7)),
            child: Row(children: [
              SizedBox(width: 20, child: _hover ? _GlyphButton(_Glyph.cross, tip: 'Close tab', color: widget.ink, size: 16, onTap: widget.onClose) : null),
              Expanded(
                child: Text(
                  widget.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: uiText(size: 12, weight: widget.shown ? FontWeight.w600 : FontWeight.w400, color: widget.ink.withValues(alpha: widget.shown ? 0.9 : 0.55)),
                ),
              ),
              SizedBox(
                width: 20,
                child: widget.bell ? Center(child: Container(width: 6, height: 6, decoration: const BoxDecoration(color: Color(0xFFFF9F0A), shape: BoxShape.circle))) : null,
              ),
            ]),
          ),
        ),
      );
}

enum _Glyph { plus, cross, up, down }

class _GlyphButton extends StatefulWidget {
  const _GlyphButton(this.glyph, {required this.tip, required this.color, required this.onTap, this.size = 22});

  final _Glyph glyph;
  final String tip;
  final Color color;
  final double size;
  final VoidCallback onTap;

  @override
  State<_GlyphButton> createState() => _GlyphButtonState();
}

class _GlyphButtonState extends State<_GlyphButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        label: widget.tip,
        child: MouseRegion(
          onEnter: (_) => setState(() => _hover = true),
          onExit: (_) => setState(() => _hover = false),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onTap,
            child: Container(
              width: widget.size,
              height: widget.size,
              decoration: BoxDecoration(color: widget.color.withValues(alpha: _hover ? 0.14 : 0), borderRadius: BorderRadius.circular(5)),
              child: CustomPaint(painter: _GlyphPainter(widget.glyph, widget.color.withValues(alpha: 0.75))),
            ),
          ),
        ),
      );
}

class _GlyphPainter extends CustomPainter {
  _GlyphPainter(this.glyph, this.color);
  final _Glyph glyph;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = color
      ..strokeWidth = 1.5
      ..strokeCap = StrokeCap.round;
    final c = size.center(Offset.zero);
    final r = size.width * 0.23;
    void line(double x1, double y1, double x2, double y2) => canvas.drawLine(c + Offset(x1, y1) * r, c + Offset(x2, y2) * r, p);
    switch (glyph) {
      case _Glyph.plus:
        line(-1, 0, 1, 0);
        line(0, -1, 0, 1);
      case _Glyph.cross:
        line(-.8, -.8, .8, .8);
        line(.8, -.8, -.8, .8);
      case _Glyph.up:
        line(-1, .5, 0, -.5);
        line(0, -.5, 1, .5);
      case _Glyph.down:
        line(-1, -.5, 0, .5);
        line(0, .5, 1, -.5);
    }
  }

  @override
  bool shouldRepaint(_GlyphPainter old) => old.glyph != glyph || old.color != color;
}

class _SearchBar extends StatelessWidget {
  const _SearchBar({super.key, required this.search, required this.window, required this.profile});

  final SkalSearch search;
  final SkalWindow window;
  final SkalProfile profile;

  KeyEventResult _key(FocusNode _, KeyEvent e) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    final kb = HardwareKeyboard.instance;
    if (e.logicalKey == LogicalKeyboardKey.escape) {
      window.closeSearch();
      return KeyEventResult.handled;
    }
    if (e.logicalKey == LogicalKeyboardKey.enter || e.logicalKey == LogicalKeyboardKey.numpadEnter) {
      search.step(kb.isShiftPressed ? -1 : 1);
      return KeyEventResult.handled;
    }
    return window.onSearchKey(e);
  }

  @override
  Widget build(BuildContext context) {
    const ink = Color(0xFF000000);
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _key,
      child: Listener(
       onPointerDown: (_) => window.searching = true,
       child: Container(
        padding: const EdgeInsets.all(6),
        decoration: BoxDecoration(
          color: const Color(0xFFF2F2F5),
          borderRadius: BorderRadius.circular(10),
          boxShadow: const [BoxShadow(color: Color(0x59000000), blurRadius: 18, offset: Offset(0, 6))],
        ),
        child: ListenableBuilder(
          listenable: search,
          builder: (context, _) => Row(mainAxisSize: MainAxisSize.min, children: [
            KlaraField(controller: search.field, focusNode: search.focus, autofocus: true, placeholder: 'Find', width: 190, onChanged: search.find),
            SizedBox(
              width: 76,
              child: Text(
                search.nothing ? 'Not found' : (search.count == 0 ? '' : '${search.position} of ${search.count}${search.count >= SkalSearch.limit ? '+' : ''}'),
                textAlign: TextAlign.center,
                style: uiText(size: 11.5, color: const Color(0x99000000)),
              ),
            ),
            _GlyphButton(_Glyph.up, tip: 'Previous', color: ink, onTap: () => search.step(1)),
            _GlyphButton(_Glyph.down, tip: 'Next', color: ink, onTap: () => search.step(-1)),
            _GlyphButton(_Glyph.cross, tip: 'Done', color: ink, onTap: window.closeSearch),
          ]),
        ),
       ),
      ),
    );
  }
}
