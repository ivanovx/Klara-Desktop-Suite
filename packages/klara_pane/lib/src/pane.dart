import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:klara_applets/klara_applets.dart';
import 'package:klara_core/klara_core.dart';
import 'package:klara_ui/klara_ui.dart';


/// The Klara Pane: the top menu bar.
///
/// Behaviour (Phase 1):
/// * Left: Klara mark (system menu), focused app name in bold, then that
///   app's menus. Menus follow the focused app.
/// * A menu opens on mouse *down*. While one is open, hovering another title
///   switches to it; clicking the open title, clicking outside or Esc closes.
///   ←/→ move between menus, ↑/↓/Enter work inside a menu.
/// * Right: the [AppletHost]'s applets. A press opens the applet's panel, the
///   wheel goes to the applet, a right click offers to hide it, and ⌘‑drag
///   moves it (or takes it off the bar).
/// * Adaptive: transparent over the wallpaper with a foreground picked from
///   the wallpaper brightness; solid when Reduce Transparency is on.
class Pane extends StatefulWidget {
  const Pane({
    super.key,
    required this.controller,
    this.backdropBrightness = Brightness.dark,
    this.applets,
    this.onSystemAction,
    this.solid = false,
  });

  final ShellController controller;

  /// Brightness of the wallpaper behind the bar: dark → white text.
  final Brightness backdropBrightness;

  /// Force an opaque bar (e.g. revealed over a fullscreen window).
  final bool solid;

  /// The items on the right.
  final AppletHost? applets;

  /// System menu actions the shell does not handle itself (sleep, restart…).
  final ValueChanged<String>? onSystemAction;

  @override
  State<Pane> createState() => _PaneState();
}

/// Identifies one clickable title on the bar.
sealed class _Slot {
  const _Slot();
}

class _MenuSlot extends _Slot {
  const _MenuSlot(this.index);
  final int index; // 0 = system menu, 1 = app menu, …
  @override
  bool operator ==(Object o) => o is _MenuSlot && o.index == index;
  @override
  int get hashCode => index.hashCode;
}

class _StatusSlot extends _Slot {
  const _StatusSlot(this.id);
  final String id;
  @override
  bool operator ==(Object o) => o is _StatusSlot && o.id == id;
  @override
  int get hashCode => id.hashCode;
}

class _PaneState extends State<Pane> {
  final Map<_Slot, GlobalKey> _keys = {};
  _Slot? _open;
  GlassMenuHandle? _handle;
  int _session = 0;
  DateTime _slidAt = DateTime(0);
  String? _lastFocusedApp;

  List<MenuBarMenu> get _menus => [StandardMenus.system, ...widget.controller.focusedApp.menus];
  List<Applet> get _status => widget.applets?.visible ?? const [];

  @override
  void initState() {
    super.initState();
    widget.applets?.onOpenPanel = _openApplet;
  }

  @override
  void didUpdateWidget(Pane old) {
    super.didUpdateWidget(old);
    if (old.applets == widget.applets) return;
    old.applets?.onOpenPanel = null;
    widget.applets?.onOpenPanel = _openApplet;
  }

  /// Also for one without a place on the bar: below Control Centre, or in the
  /// corner.
  void _openApplet(String id) => WidgetsBinding.instance
    ..addPostFrameCallback((_) {
      if (mounted && _open != _StatusSlot(id)) _openSlot(_StatusSlot(id));
    })
    ..scheduleFrame();

  GlobalKey _keyFor(_Slot s) => _keys.putIfAbsent(s, GlobalKey.new);

  @override
  void dispose() {
    widget.applets?.onOpenPanel = null;
    _handle?.close();
    widget.controller.setModal(this, false);
    super.dispose();
  }

  List<MenuEntry> _itemsFor(_Slot slot) => switch (slot) {
        _MenuSlot(:final index) => _menus[index].items,
        _StatusSlot() => const [],
      };

  void _openSlot(_Slot slot, {bool options = false}) {
    final applet = slot is _StatusSlot ? widget.applets?.byId(slot.id) : null;
    if (slot is _StatusSlot && applet == null) return;
    final ctx = _keyFor(slot).currentContext ?? _keyFor(const _StatusSlot('control_center')).currentContext;
    final Offset anchor;
    if (ctx != null) {
      final box = ctx.findRenderObject()! as RenderBox;
      anchor = box.localToGlobal(Offset(applet != null ? box.size.width : 0, box.size.height + 3));
    } else if (applet != null) {
      final box = context.findRenderObject()! as RenderBox;
      anchor = box.localToGlobal(Offset(box.size.width - 6, box.size.height + 3));
    } else {
      return;
    }

    _handle?.close(); // previous session ends silently (session check below)
    final session = ++_session;
    setState(() => _open = slot);

    final barrier = const EdgeInsets.only(top: KlaraTokens.paneHeight);
    final GlassMenuHandle handle;
    if (applet != null && !options) {
      // Panels have fields: the keyboard is the shell's while one is open.
      widget.controller.setModal(this, true);
      applet.onOpened();
      handle = showGlassPanel(
        context: context,
        anchor: anchor,
        align: GlassMenuAlign.end,
        builder: applet.buildPanel,
        barrierInsets: barrier,
        onLeft: () => _step(-1),
        onRight: () => _step(1),
      );
      handle.result.then((_) {
        applet.onClosed();
        if (mounted && session == _session) widget.controller.setModal(this, false);
      });
    } else {
      widget.controller.setModal(this, false);
      handle = showGlassMenu(
        context: context,
        anchor: anchor,
        align: applet != null ? GlassMenuAlign.end : GlassMenuAlign.start,
        items: applet != null
            ? [
                if (applet.settingsPage != null) MenuAction('settings', '${applet.name} Settings…'),
                const MenuAction('hide', 'Hide from Menu Bar'),
                const MenuDivider(),
                const MenuAction('menubar', 'Menu Bar Settings…'),
              ]
            : _itemsFor(slot),
        barrierInsets: barrier,
        onLeft: () => _step(-1),
        onRight: () => _step(1),
      );
    }
    _handle = handle;
    handle.result.then((action) {
      if (!mounted) return;
      if (session == _session) {
        setState(() {
          _open = null;
          _handle = null;
        });
      }
      if (action != null) _dispatch(slot, action);
    });
  }

  /// ←/→ inside an open menu: move to the neighbouring title.
  void _step(int delta) {
    final slots = <_Slot>[
      for (var i = 0; i < _menus.length; i++) _MenuSlot(i),
      for (final s in _status) _StatusSlot(s.id),
    ];
    final i = slots.indexOf(_open ?? slots.first);
    final next = slots[(i + delta) % slots.length];
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        if (mounted) _openSlot(next);
      })
      ..scheduleFrame(); // nothing else may be moving
  }

  void _onTitleDown(_Slot slot) {
    if (_open == slot) {
      // The pointer just slid here and opened it; the press meant the same.
      if (DateTime.now().difference(_slidAt) > const Duration(milliseconds: 500)) _handle?.close();
    } else {
      _openSlot(slot);
    }
  }

  void _onTitleHover(_Slot slot) {
    if (_open == null || _open == slot) return;
    _slidAt = DateTime.now();
    _openSlot(slot);
  }

  // ── ⌘‑drag ───────────────────────────────────────────────────────────────

  String? _dragging;
  Offset _dragAt = Offset.zero;

  /// Far enough below the bar, letting go takes the item off it.
  bool get _dragOff => _dragAt.dy > KlaraTokens.paneHeight * 2;

  void _onAppletDown(Applet a, PointerDownEvent e) {
    if (e.buttons == kSecondaryButton) return _openSlot(_StatusSlot(a.id), options: true);
    if (e.buttons != kPrimaryButton) return;
    if (HardwareKeyboard.instance.isMetaPressed) {
      _handle?.close();
      setState(() {
        _dragging = a.id;
        _dragAt = e.position;
      });
    } else if (_open != null || !a.onPressed()) {
      _onTitleDown(_StatusSlot(a.id));
    }
  }

  void _onAppletMove(PointerMoveEvent e) {
    final id = _dragging;
    if (id == null) return;
    setState(() => _dragAt = e.position);
    if (_dragOff) return;
    // Before the first item whose middle is to the right of the pointer.
    final others = _status.where((a) => a.id != id).toList();
    String? before;
    for (final a in others) {
      final box = _keyFor(_StatusSlot(a.id)).currentContext?.findRenderObject() as RenderBox?;
      if (box != null && e.position.dx < box.localToGlobal(box.size.center(Offset.zero)).dx) {
        before = a.id;
        break;
      }
    }
    if (before == null && others.isNotEmpty) {
      // Right of the last one shown, not behind hidden ones further on.
      final all = widget.applets!.applets;
      final next = all.indexWhere((a) => a.id == others.last.id) + 1;
      before = next < all.length ? all[next].id : null;
      if (before == id) return;
    }
    widget.applets!.move(id, before: before);
  }

  void _onAppletUp() {
    final id = _dragging;
    if (id == null) return;
    if (_dragOff) widget.applets?.byId(id)?.show = AppletShow.never;
    setState(() => _dragging = null);
  }

  void _dispatch(_Slot slot, MenuAction action) {
    final c = widget.controller;
    switch (slot) {
      case _MenuSlot(index: 0):
        switch (action.id) {
          case 'system_settings':
          case 'pod_store':
            c.performMenuAction(c.focusedAppId, action.id);
          default:
            widget.onSystemAction?.call(action.id);
        }
      case _MenuSlot():
        c.performMenuAction(c.focusedAppId, action.id);
      case _StatusSlot(:final id):
        final a = widget.applets?.byId(id);
        switch (action.id) {
          case 'hide':
            a?.show = AppletShow.never;
          case 'settings':
            widget.applets?.openSettings(a!.settingsPage!);
          default:
            widget.applets?.openSettings(action.id);
        }
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(listenable: Listenable.merge([widget.controller, widget.applets]), builder: _buildBar);
  }

  Widget _buildBar(BuildContext context, Widget? _) {
    final c = widget.controller;
    // Focus changed while a menu is open (e.g. a window was clicked): close it.
    if (_lastFocusedApp != null && _lastFocusedApp != c.focusedAppId && _open != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _handle?.close());
    }
    _lastFocusedApp = c.focusedAppId;

    final glass = GlassSettings.of(context);
    final solid = glass.reduceTransparency || widget.solid;
    final darkText = solid ? glass.dark : widget.backdropBrightness == Brightness.dark;
    final fg = darkText ? const Color(0xFFFFFFFF) : const Color(0xE6000000);
    final shadows = solid ? null : KlaraTokens.textOnWallpaperShadow;
    final base = KlaraTokens.text.copyWith(color: fg, fontSize: 13.5, shadows: shadows);
    final menus = _menus;

    final left = <Widget>[
      _PaneButton(
        key: _keyFor(const _MenuSlot(0)),
        active: _open == const _MenuSlot(0),
        lightHighlight: darkText,
        onDown: () => _onTitleDown(const _MenuSlot(0)),
        onHover: () => _onTitleHover(const _MenuSlot(0)),
        padding: const EdgeInsets.symmetric(horizontal: 11),
        child: KlaraLogo(size: 15, color: fg, shadows: shadows),
      ),
      for (var i = 1; i < menus.length; i++)
        _PaneButton(
          key: _keyFor(_MenuSlot(i)),
          active: _open == _MenuSlot(i),
          lightHighlight: darkText,
          onDown: () => _onTitleDown(_MenuSlot(i)),
          onHover: () => _onTitleHover(_MenuSlot(i)),
          child: Text(
            menus[i].title,
            style: i == 1 ? base.copyWith(fontWeight: FontWeight.w700) : base.copyWith(fontWeight: FontWeight.w500),
          ),
        ),
    ];

    final right = <Widget>[
      for (final a in _status)
        Listener(
          key: ValueKey(a.id),
          onPointerMove: _onAppletMove,
          onPointerUp: (_) => _onAppletUp(),
          onPointerCancel: (_) => _onAppletUp(),
          onPointerSignal: (e) {
            if (e is PointerScrollEvent && e.scrollDelta.dy != 0) a.onScroll(-e.scrollDelta.dy.sign);
          },
          child: Opacity(
            opacity: _dragging != a.id ? 1 : (_dragOff ? 0.25 : 0.6),
            child: _PaneButton(
              key: _keyFor(_StatusSlot(a.id)),
              active: _open == _StatusSlot(a.id),
              lightHighlight: darkText,
              onPress: (e) => _onAppletDown(a, e),
              onHover: () => _onTitleHover(_StatusSlot(a.id)),
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: a.buildIcon(context, AppletStyle(color: fg, text: base.copyWith(fontWeight: FontWeight.w500))),
            ),
          ),
        ),
    ];

    Widget bar = SizedBox(
      height: KlaraTokens.paneHeight,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Row(
          children: [
            ...left,
            const Spacer(),
            ...right,
          ],
        ),
      ),
    );

    if (solid) {
      bar = DecoratedBox(
        decoration: BoxDecoration(
          color: glass.dark ? const Color(0xFF242428) : const Color(0xFFF2F2F5),
          border: Border(
            bottom: BorderSide(
              color: (glass.dark ? const Color(0xFFFFFFFF) : const Color(0xFF000000)).withValues(alpha: 0.1),
              width: 0.5,
            ),
          ),
        ),
        child: bar,
      );
    } else {
      // Faint scrim keeps text legible on busy wallpapers; the bar itself
      // stays transparent, like a Liquid Glass menu bar.
      bar = DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              (darkText ? const Color(0xFF000000) : const Color(0xFFFFFFFF)).withValues(alpha: 0.16),
              (darkText ? const Color(0xFF000000) : const Color(0xFFFFFFFF)).withValues(alpha: 0.0),
            ],
          ),
        ),
        child: bar,
      );
    }
    return bar;
  }
}

/// A title or status item: highlights as a glass pill while its menu is open.
class _PaneButton extends StatelessWidget {
  const _PaneButton({
    super.key,
    required this.active,
    required this.lightHighlight,
    this.onDown,
    this.onPress,
    required this.onHover,
    required this.child,
    this.padding = const EdgeInsets.symmetric(horizontal: 9),
  });

  final bool active;
  final bool lightHighlight;
  final VoidCallback? onDown;

  /// Any button, with the event.
  final ValueChanged<PointerDownEvent>? onPress;
  final VoidCallback onHover;
  final Widget child;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    final hl = (lightHighlight ? const Color(0xFFFFFFFF) : const Color(0xFF000000))
        .withValues(alpha: lightHighlight ? 0.26 : 0.12);
    return MouseRegion(
      onEnter: (_) => onHover(),
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (e) {
          onPress?.call(e);
          if (e.buttons == 1) onDown?.call();
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: AnimatedContainer(
            duration: KlaraTokens.fast,
            padding: padding,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: active ? hl : hl.withValues(alpha: 0),
              borderRadius: BorderRadius.circular(KlaraTokens.menuItemRadius),
            ),
            child: child,
          ),
        ),
      ),
    );
  }
}
