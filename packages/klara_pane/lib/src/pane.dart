import 'package:flutter/widgets.dart';
import 'package:klara_core/klara_core.dart';
import 'package:klara_ui/klara_ui.dart';

import 'clock.dart';
import 'status_icons.dart';

/// One entry on the right side of the Pane.
@immutable
class PaneStatusItem {
  const PaneStatusItem({required this.id, required this.builder, this.menu = const []});

  final String id;
  final Widget Function(Color foreground) builder;
  final List<MenuEntry> menu;
}

/// The Klara Pane: the top menu bar.
///
/// Behaviour (Phase 1):
/// * Left: Klara mark (system menu), focused app name in bold, then that
///   app's menus. Menus follow the focused app.
/// * A menu opens on mouse *down*. While one is open, hovering another title
///   switches to it; clicking the open title, clicking outside or Esc closes.
///   ←/→ move between menus, ↑/↓/Enter work inside a menu.
/// * Right: status items with their own menus, then the clock.
/// * Adaptive: transparent over the wallpaper with a foreground picked from
///   the wallpaper brightness; solid when Reduce Transparency is on.
class Pane extends StatefulWidget {
  const Pane({
    super.key,
    required this.controller,
    this.backdropBrightness = Brightness.dark,
    this.use24h = false,
    this.statusItems,
    this.onSystemAction,
    this.solid = false,
  });

  final ShellController controller;

  /// Brightness of the wallpaper behind the bar: dark → white text.
  final Brightness backdropBrightness;
  final bool use24h;

  /// Force an opaque bar (e.g. revealed over a fullscreen window).
  final bool solid;

  /// Defaults to [defaultStatusItems].
  final List<PaneStatusItem>? statusItems;

  /// System menu actions the shell does not handle itself (sleep, restart…).
  final ValueChanged<String>? onSystemAction;

  static final List<PaneStatusItem> defaultStatusItems = [
    PaneStatusItem(
      id: 'battery',
      builder: (c) => PaneGlyphIcon(PaneGlyph.battery, color: c, level: 0.86),
      menu: const [
        MenuAction('battery_info', 'Battery  86%', enabled: false),
        MenuAction('power_source', 'Power Source: Battery', enabled: false),
        MenuDivider(),
        MenuAction('battery_settings', 'Battery Settings…'),
      ],
    ),
    PaneStatusItem(
      id: 'wifi',
      builder: (c) => PaneGlyphIcon(PaneGlyph.wifi, color: c),
      menu: const [
        MenuAction('wifi_toggle', 'Wi‑Fi', checked: true),
        MenuDivider(),
        MenuAction('net_home', 'Klara‑Home', checked: true),
        MenuAction('net_office', 'Office 5G'),
        MenuAction('net_guest', 'Guest'),
        MenuDivider(),
        MenuAction('wifi_settings', 'Wi‑Fi Settings…'),
      ],
    ),
    PaneStatusItem(
      id: 'control_center',
      builder: (c) => PaneGlyphIcon(PaneGlyph.controlCenter, color: c),
      menu: const [
        MenuAction('cc_wifi', 'Wi‑Fi', checked: true),
        MenuAction('cc_bluetooth', 'Bluetooth', checked: true),
        MenuAction('cc_airdrop', 'Nearby Share'),
        MenuDivider(),
        MenuAction('cc_reduce_transparency', 'Reduce Transparency'),
        MenuAction('cc_dark', 'Dark Glass'),
      ],
    ),
    PaneStatusItem(
      id: 'focus',
      builder: (c) => PaneGlyphIcon(PaneGlyph.focus, color: c),
      menu: const [
        MenuAction('focus_dnd', 'Do Not Disturb'),
        MenuAction('focus_work', 'Work'),
        MenuAction('focus_sleep', 'Sleep'),
        MenuDivider(),
        MenuAction('focus_settings', 'Focus Settings…'),
      ],
    ),
  ];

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
  String? _lastFocusedApp;

  List<MenuBarMenu> get _menus => [StandardMenus.system, ...widget.controller.focusedApp.menus];
  List<PaneStatusItem> get _status => widget.statusItems ?? Pane.defaultStatusItems;

  GlobalKey _keyFor(_Slot s) => _keys.putIfAbsent(s, GlobalKey.new);

  @override
  void dispose() {
    _handle?.close();
    super.dispose();
  }

  List<MenuEntry> _itemsFor(_Slot slot) => switch (slot) {
        _MenuSlot(:final index) => _menus[index].items,
        _StatusSlot(:final id) => _status.firstWhere((s) => s.id == id).menu,
      };

  void _openSlot(_Slot slot) {
    final ctx = _keyFor(slot).currentContext;
    if (ctx == null) return;
    final box = ctx.findRenderObject()! as RenderBox;
    final isStatus = slot is _StatusSlot;
    final anchor = box.localToGlobal(Offset(isStatus ? box.size.width : 0, box.size.height + 3));

    _handle?.close(); // previous session ends silently (session check below)
    final session = ++_session;
    setState(() => _open = slot);

    final handle = showGlassMenu(
      context: context,
      anchor: anchor,
      align: isStatus ? GlassMenuAlign.end : GlassMenuAlign.start,
      items: _itemsFor(slot),
      barrierInsets: const EdgeInsets.only(top: KlaraTokens.paneHeight),
      onLeft: () => _step(-1),
      onRight: () => _step(1),
    );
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
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _openSlot(next);
    });
  }

  void _onTitleDown(_Slot slot) {
    if (_open == slot) {
      _handle?.close();
    } else {
      _openSlot(slot);
    }
  }

  void _onTitleHover(_Slot slot) {
    if (_open != null && _open != slot) _openSlot(slot);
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
      case _StatusSlot():
        widget.onSystemAction?.call(action.id);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(listenable: widget.controller, builder: _buildBar);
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
      for (final s in _status)
        _PaneButton(
          key: _keyFor(_StatusSlot(s.id)),
          active: _open == _StatusSlot(s.id),
          lightHighlight: darkText,
          onDown: () => _onTitleDown(_StatusSlot(s.id)),
          onHover: () => _onTitleHover(_StatusSlot(s.id)),
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: s.builder(fg),
        ),
      _PaneButton(
        active: false,
        lightHighlight: darkText,
        onDown: () {},
        onHover: () {},
        child: PaneClock(style: base.copyWith(fontWeight: FontWeight.w500), use24h: widget.use24h),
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
    required this.onDown,
    required this.onHover,
    required this.child,
    this.padding = const EdgeInsets.symmetric(horizontal: 9),
  });

  final bool active;
  final bool lightHighlight;
  final VoidCallback onDown;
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
          if (e.buttons == 1) onDown();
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
