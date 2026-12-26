import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:klara_applets/klara_applets.dart';
import 'package:klara_ui/klara_ui.dart';

import 'pixels.dart';
import 'status_items.dart';

/// A program's icon in the Pane. Like the applets of Klara it can be moved
/// and hidden, and its place is remembered for the next time.
class StatusItemApplet extends AppletBase {
  StatusItemApplet(this.item, this.id) : super([item]);

  final StatusItem item;
  @override
  final String id;

  VoidCallback? _close;

  @override
  String get name => item.title;
  @override
  bool get active => !item.passive;
  @override
  AppletShow get defaultShow => AppletShow.whenActive;
  @override
  double get panelWidth => 260;

  /// Without a menu the click is the program's.
  @override
  bool onPressed() {
    if (item.hasMenu) return false;
    item.activate();
    return true;
  }

  @override
  void onScroll(double steps) => item.scroll(steps.round());

  @override
  void onOpened() {
    super.onOpened();
    item.openMenu();
  }

  @override
  void onClosed() {
    super.onClosed();
    _open.clear();
    item.closeMenu();
  }

  /// The program left: so does its open menu.
  void closePanel() => _close?.call();

  @override
  Widget buildIcon(BuildContext context, AppletStyle style) {
    const size = 17.0;
    final icon = item.iconName, dir = item.iconDir;
    if (icon.isEmpty && item.pixels != null) return PixelsView(item.pixels!, size: size);
    if (dir.isNotEmpty && icon.isNotEmpty) {
      for (final ext in const ['svg', 'png']) {
        final f = '$dir/$icon.$ext';
        if (File(f).existsSync()) return AppIcon(iconName: f, size: size);
      }
    }
    if (item.pixels != null && IconLookup.instance.resolve(icon, KlaraIconTheme.of(context).assetDir) == null) return PixelsView(item.pixels!, size: size);
    return AppIcon(iconName: icon, size: size);
  }

  // ── menu ─────────────────────────────────────────────────────────────────

  /// Submenus that are unfolded.
  final Set<int> _open = {};

  @override
  Widget buildPanel(BuildContext context, VoidCallback close) {
    _close = close;
    return super.buildPanel(context, close);
  }

  @override
  Widget buildContent(BuildContext context, VoidCallback close) {
    final menu = item.menu;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (!item.menuOnly) ...[
        PanelRow(
          title: 'Open ${item.title}',
          onTap: () {
            close();
            item.activate();
          },
        ),
        if (menu != null && menu.children.isNotEmpty) const PanelDivider(),
      ],
      if (menu != null) ..._rows(context, menu.children, close, 0),
    ]);
  }

  Iterable<Widget> _rows(BuildContext context, List<MenuNode> nodes, VoidCallback close, int depth) sync* {
    final ticks = nodes.any((n) => n.checked != null);
    for (final (i, n) in nodes.indexed) {
      if (n.separator) {
        // Hidden entries leave separators at the ends and next to each other.
        if (i > 0 && i < nodes.length - 1 && !nodes[i - 1].separator) yield const PanelDivider();
        continue;
      }
      final open = _open.contains(n.id);
      yield Opacity(
        opacity: n.enabled ? 1 : 0.4,
        child: Padding(
          padding: EdgeInsets.only(left: depth * 14),
          child: PanelRow(
            title: n.label,
            checked: ticks ? n.checked ?? false : null,
            trailing: n.submenu ? Text(open ? '⌄' : '›', style: PanelColors.of(context).style(color: PanelColors.of(context).muted)) : null,
            onTap: !n.enabled
                ? null
                : n.submenu
                    ? () {
                        if (!_open.remove(n.id)) {
                          _open.add(n.id);
                          item.openSubmenu(n);
                        }
                        changed();
                      }
                    : () {
                        close();
                        item.click(n);
                      },
          ),
        ),
      );
      if (n.submenu && open) yield* _rows(context, n.children, close, depth + 1);
    }
  }
}
