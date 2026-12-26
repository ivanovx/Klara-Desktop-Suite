import 'package:flutter/widgets.dart';
import 'package:klara_applets/klara_applets.dart';
import 'package:klara_ui/klara_ui.dart';

import 'notifications.dart';
import 'pixels.dart';

/// The body of a notification: `<b>`, `<i>` and `<u>` show, other tags of the
/// specification leave their text, and what is not markup stays as written.
List<InlineSpan> notificationText(String body) {
  final spans = <InlineSpan>[];
  final open = <String>[];
  var at = 0;
  void text(String s) {
    if (s.isEmpty) return;
    final plain = s.replaceAllMapped(RegExp('&(amp|lt|gt|quot|apos|#([0-9]{1,6}));'), (m) {
      final code = int.tryParse(m[2] ?? '');
      if (code != null) return code > 0 && code <= 0x10FFFF && (code < 0xD800 || code > 0xDFFF) ? String.fromCharCode(code) : m[0]!;
      return const {'amp': '&', 'lt': '<', 'gt': '>', 'quot': '"', 'apos': "'"}[m[1]]!;
    });
    spans.add(TextSpan(
      text: plain,
      style: TextStyle(
        fontWeight: open.contains('b') ? FontWeight.w700 : null,
        fontStyle: open.contains('i') ? FontStyle.italic : null,
        decoration: open.contains('u') ? TextDecoration.underline : null,
      ),
    ));
  }

  for (final m in RegExp(r'<(/?)(b|i|u|a|img|br)(?:\s[^<>]*)?/?>', caseSensitive: false).allMatches(body)) {
    text(body.substring(at, m.start));
    at = m.end;
    final tag = m[2]!.toLowerCase();
    if (tag == 'br') {
      text('\n');
    } else if (tag != 'img') {
      m[1]!.isEmpty ? open.add(tag) : open.remove(tag);
    }
  }
  text(body.substring(at));
  return spans;
}

/// The icon to show for the program that sent [n]: a name or a path.
typedef NotificationIcon = String Function(AppNotification n);

String _ownIcon(AppNotification n) => n.icon.isNotEmpty ? n.icon : n.desktopEntry ?? '';

/// One notification, as a banner and in the list.
class NotificationCard extends StatefulWidget {
  const NotificationCard({super.key, required this.service, required this.notification, this.iconOf = _ownIcon, this.bodyLines = 3, this.onUsed});

  final NotificationService service;
  final AppNotification notification;
  final NotificationIcon iconOf;
  final int bodyLines;

  /// It was clicked, or one of its buttons.
  final VoidCallback? onUsed;

  @override
  State<NotificationCard> createState() => _NotificationCardState();
}

class _NotificationCardState extends State<NotificationCard> {
  bool _hover = false;

  void _use(String key) {
    widget.onUsed?.call();
    widget.service.invoke(widget.notification, key);
  }

  void _enter(bool on) {
    setState(() => _hover = on);
    widget.service.hold(widget.notification.id, on);
  }

  static String _ago(DateTime t) {
    final d = DateTime.now().difference(t);
    return d.inMinutes < 1 ? 'now' : d.inHours < 1 ? '${d.inMinutes}m' : d.inDays < 1 ? '${d.inHours}h' : '${d.inDays}d';
  }

  @override
  Widget build(BuildContext context) {
    final n = widget.notification;
    final c = PanelColors.of(context);
    final icon = widget.iconOf(n), about = n.imagePath;
    final Widget? image = n.image != null
        ? PixelsView(n.image!, size: 34)
        : about != null && about != icon
            ? AppIcon(iconName: about, size: 34)
            : null;
    return Semantics(
      container: true,
      child: MouseRegion(
        onEnter: (_) => _enter(true),
        onExit: (_) => _enter(false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _use('default'),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Padding(padding: const EdgeInsets.only(top: 1), child: AppIcon(iconName: icon, size: 34)),
              const SizedBox(width: 10),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(n.summary.isEmpty ? n.appName : n.summary, maxLines: 2, overflow: TextOverflow.ellipsis, style: c.style(weight: FontWeight.w700)),
                  if (n.body.isNotEmpty)
                    Text.rich(TextSpan(children: notificationText(n.body)), maxLines: widget.bodyLines, overflow: TextOverflow.ellipsis, style: c.style(size: 12.5)),
                ]),
              ),
              const SizedBox(width: 8),
              Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                SizedBox(
                  height: 18,
                  child: _hover
                      ? Semantics(
                          button: true,
                          label: 'Close',
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () => widget.service.close(n.id),
                            child: Padding(padding: const EdgeInsets.only(left: 8), child: Text('✕', style: c.style(size: 12, color: c.muted))),
                          ),
                        )
                      : Text(_ago(n.time), style: c.style(size: 11, color: c.muted)),
                ),
                if (image != null) ClipRRect(borderRadius: BorderRadius.circular(6), child: image),
              ]),
            ]),
            if (n.progress case final p?)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(2),
                  child: SizedBox(
                    height: 4,
                    child: ColoredBox(
                      color: c.fill,
                      child: FractionallySizedBox(alignment: Alignment.centerLeft, widthFactor: p / 100, child: const ColoredBox(color: KlaraTokens.accent)),
                    ),
                  ),
                ),
              ),
            if (n.buttons.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Wrap(alignment: WrapAlignment.end, spacing: 6, runSpacing: 6, children: [for (final (key, label) in n.buttons) PanelButton(label, onTap: () => _use(key))]),
              ),
          ]),
        ),
      ),
    );
  }
}

/// The banners in the corner of the desktop.
class NotificationBanners extends StatelessWidget {
  const NotificationBanners({super.key, required this.service, this.iconOf = _ownIcon});

  final NotificationService service;
  final NotificationIcon iconOf;

  static const width = 340.0;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: service,
        builder: (context, _) => Column(mainAxisSize: MainAxisSize.min, children: [
          for (final n in service.banners)
            TweenAnimationBuilder<double>(
              key: ValueKey(n.id),
              tween: Tween(begin: 1, end: 0),
              duration: KlaraTokens.medium,
              curve: Curves.easeOutCubic,
              builder: (_, t, child) => Transform.translate(offset: Offset(t * (width + 20), 0), child: child),
              child: Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: SizedBox(
                  width: width,
                  child: GlassSurface(
                    borderRadius: BorderRadius.circular(16),
                    padding: const EdgeInsets.all(12),
                    child: NotificationCard(service: service, notification: n, iconOf: iconOf),
                  ),
                ),
              ),
            ),
        ]),
      );
}

/// What came in, and "Do Not Disturb".
class NotificationsApplet extends AppletBase {
  NotificationsApplet(this.service, {this.iconOf = _ownIcon}) : super([service]);

  final NotificationService service;
  final NotificationIcon iconOf;

  String? _missing = 'Not connected yet.';

  /// Why programs cannot reach us; null when they can.
  set missing(String? why) {
    _missing = why;
    changed();
  }

  @override
  String get id => 'notifications';
  @override
  String get name => 'Notifications';
  @override
  bool get available => _missing == null;
  @override
  String? get unavailableReason => _missing;
  @override
  bool get active => service.all.isNotEmpty;
  @override
  bool get hasTile => true;
  @override
  double get panelWidth => 350;

  bool get quiet => service.quiet;
  set quiet(bool v) {
    service.quiet = v;
    setPref('quiet', v);
  }

  @override
  void onAttached() => service.quiet = pref('quiet', false);

  @override
  void onOpened() {
    super.onOpened();
    service
      ..endBanners()
      ..markRead();
  }

  @override
  void changed() {
    super.changed();
    if (isOpen) service.markRead(); // seen as they come
  }

  @override
  Widget buildIcon(BuildContext context, AppletStyle style) => Stack(clipBehavior: Clip.none, children: [
        GlyphIcon(quiet ? AppletGlyph.moon : AppletGlyph.bell, color: style.color),
        if (service.unread > 0 && !quiet)
          const Positioned(
            right: -1,
            top: -1,
            child: SizedBox.square(dimension: 6, child: DecoratedBox(decoration: BoxDecoration(color: Color(0xFFFF453A), shape: BoxShape.circle))),
          ),
      ]);

  @override
  Widget buildTile(BuildContext context, VoidCallback open) =>
      PanelTile(glyph: AppletGlyph.moon, on: quiet, title: 'Do Not Disturb', subtitle: quiet ? 'On' : 'Off', onToggle: () => quiet = !quiet, onOpen: open);

  @override
  Widget buildContent(BuildContext context, VoidCallback close) {
    final all = service.all;
    final c = PanelColors.of(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      PanelRow(title: 'Do Not Disturb', glyph: AppletGlyph.moon, on: quiet, trailing: KlaraSwitch(value: quiet, onChanged: (v) => quiet = v)),
      const PanelDivider(),
      if (all.isEmpty) const PanelNote('No notifications.'),
      for (final n in all)
        Container(
          key: ValueKey(n.id),
          margin: const EdgeInsets.fromLTRB(3, 3, 3, 3),
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(color: c.hover, borderRadius: BorderRadius.circular(12)),
          child: NotificationCard(service: service, notification: n, iconOf: iconOf, bodyLines: 6, onUsed: close),
        ),
      if (all.isNotEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(9, 6, 9, 4),
          child: Align(alignment: Alignment.centerRight, child: PanelButton('Clear All', onTap: service.clear)),
        ),
    ]);
  }
}
