import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:klara_core/klara_core.dart';
import 'package:klara_ui/klara_ui.dart';

import 'file_icon.dart';
import 'finder_service.dart';

/// Finder's floating panels above the windows: alert / question sheets,
/// the Get Info panel and the progress of long operations.
class FinderPanels extends StatelessWidget {
  const FinderPanels({super.key, required this.service});

  final FinderService service;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: service,
      builder: (context, _) {
        final d = service.dialog;
        final info = service.info;
        final p = service.progress;
        return Stack(children: [
          if (info != null)
            Positioned(
              right: 40,
              top: KlaraTokens.paneHeight + 40,
              child: _InfoPanel(key: ValueKey(info.entry.path), service: service, info: info),
            ),
          if (p != null)
            Positioned(
              left: 0,
              right: 0,
              top: KlaraTokens.paneHeight + 16,
              child: Center(child: _ProgressPanel(progress: p)),
            ),
          if (d != null) ...[
            // Modal: blocks clicks to everything else.
            const Positioned.fill(child: ModalBarrierLite()),
            Positioned.fill(child: Center(child: _DialogSheet(key: ObjectKey(d), dialog: d))),
          ],
        ]);
      },
    );
  }
}

/// A transparent full-screen click blocker.
class ModalBarrierLite extends StatelessWidget {
  const ModalBarrierLite({super.key});

  @override
  Widget build(BuildContext context) =>
      const ColoredBox(color: Color(0x14000000), child: SizedBox.expand());
}

class _DialogSheet extends StatefulWidget {
  const _DialogSheet({super.key, required this.dialog});

  final FinderDialog dialog;

  @override
  State<_DialogSheet> createState() => _DialogSheetState();
}

class _DialogSheetState extends State<_DialogSheet> {
  @override
  Widget build(BuildContext context) {
    final d = widget.dialog;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0.92, end: 1),
      duration: KlaraTokens.medium,
      curve: Curves.easeOutBack,
      builder: (context, v, child) => Transform.scale(scale: v, child: child),
      child: GlassSurface(
        borderRadius: BorderRadius.circular(18),
        tint: const Color(0xFFF2F2F5),
        child: SizedBox(
          width: 300,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 22, 20, 16),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              AppIcon(iconName: d.icon, size: 56, fallback: 'system-file-manager'),
              const SizedBox(height: 12),
              Text(d.title, textAlign: TextAlign.center, style: finderText(weight: FontWeight.w700)),
              if (d.message != null) ...[
                const SizedBox(height: 6),
                Text(d.message!, textAlign: TextAlign.center, style: finderText(size: 11.5, color: const Color(0xB3000000))),
              ],
              if (d.applyToAll) ...[
                const SizedBox(height: 10),
                GestureDetector(
                  onTap: () => setState(() => d.applyChecked = !d.applyChecked),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Container(
                      width: 14,
                      height: 14,
                      decoration: BoxDecoration(
                        color: d.applyChecked ? KlaraTokens.accent : const Color(0xFFFFFFFF),
                        borderRadius: BorderRadius.circular(4),
                        border: Border.all(color: const Color(0x40000000)),
                      ),
                      child: d.applyChecked
                          ? const Center(child: Text('✓', style: TextStyle(fontSize: 10, height: 1, color: Color(0xFFFFFFFF))))
                          : null,
                    ),
                    const SizedBox(width: 6),
                    Text('Apply to All', style: finderText(size: 12)),
                  ]),
                ),
              ],
              const SizedBox(height: 16),
              // macOS stacks buttons vertically in narrow alerts when > 2.
              if (d.buttons.length <= 2)
                Row(children: [
                  for (var i = 0; i < d.buttons.length; i++) ...[
                    if (i > 0) const SizedBox(width: 8),
                    Expanded(child: _SheetButton(label: d.buttons[i], primary: i == d.defaultButton, onTap: () => d.answer(i))),
                  ],
                ])
              else
                Column(children: [
                  for (final i in [for (var k = d.buttons.length - 1; k >= 0; k--) k]) ...[
                    _SheetButton(label: d.buttons[i], primary: i == d.defaultButton, onTap: () => d.answer(i)),
                    const SizedBox(height: 6),
                  ],
                ]),
            ]),
          ),
        ),
      ),
    );
  }
}

class _SheetButton extends StatefulWidget {
  const _SheetButton({required this.label, required this.primary, required this.onTap});

  final String label;
  final bool primary;
  final VoidCallback onTap;

  @override
  State<_SheetButton> createState() => _SheetButtonState();
}

class _SheetButtonState extends State<_SheetButton> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final bg = widget.primary ? KlaraTokens.accent : const Color(0x14000000);
    return GestureDetector(
      onTapDown: (_) => setState(() => _down = true),
      onTapCancel: () => setState(() => _down = false),
      onTapUp: (_) => setState(() => _down = false),
      onTap: widget.onTap,
      child: Container(
        height: 30,
        width: double.infinity,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: _down ? Color.lerp(bg, const Color(0xFF000000), 0.15) : bg,
          borderRadius: BorderRadius.circular(9),
        ),
        child: Text(
          widget.label,
          style: finderText(
            size: 13,
            weight: FontWeight.w500,
            color: widget.primary ? const Color(0xFFFFFFFF) : const Color(0xE0000000),
          ),
        ),
      ),
    );
  }
}

class _ProgressPanel extends StatelessWidget {
  const _ProgressPanel({required this.progress});

  final OperationProgress progress;

  @override
  Widget build(BuildContext context) {
    final p = progress;
    final frac = p.total <= 1 ? null : (p.done / p.total).clamp(0.0, 1.0);
    return GlassSurface(
      borderRadius: BorderRadius.circular(14),
      tint: const Color(0xFFF2F2F5),
      child: SizedBox(
        width: 340,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text(p.label, overflow: TextOverflow.ellipsis, style: finderText(size: 12.5, weight: FontWeight.w600)),
            const SizedBox(height: 8),
            _Bar(value: frac),
            if (frac != null) ...[
              const SizedBox(height: 4),
              Text('${p.done} of ${p.total}', style: finderText(size: 11, color: const Color(0x8C000000))),
            ],
          ]),
        ),
      ),
    );
  }
}

/// Thin progress bar; [value] null = indeterminate (sliding segment).
class _Bar extends StatefulWidget {
  const _Bar({this.value});

  final double? value;

  @override
  State<_Bar> createState() => _BarState();
}

class _BarState extends State<_Bar> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1100))..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(3),
      child: SizedBox(
        height: 6,
        child: LayoutBuilder(builder: (context, c) {
          final w = c.maxWidth;
          return Stack(children: [
            const Positioned.fill(child: ColoredBox(color: Color(0x1A000000))),
            if (widget.value != null)
              Positioned(left: 0, top: 0, bottom: 0, width: w * widget.value!, child: const ColoredBox(color: KlaraTokens.accent))
            else
              AnimatedBuilder(
                animation: _c,
                builder: (context, _) => Positioned(
                  left: (w * 1.4) * _c.value - w * 0.4,
                  top: 0,
                  bottom: 0,
                  width: w * 0.4,
                  child: const ColoredBox(color: KlaraTokens.accent),
                ),
              ),
          ]);
        }),
      ),
    );
  }
}

class _InfoPanel extends StatefulWidget {
  const _InfoPanel({super.key, required this.service, required this.info});

  final FinderService service;
  final InfoState info;

  @override
  State<_InfoPanel> createState() => _InfoPanelState();
}

class _InfoPanelState extends State<_InfoPanel> {
  Offset _drag = Offset.zero;

  @override
  Widget build(BuildContext context) {
    final info = widget.info;
    final e = info.entry;
    final s = widget.service;
    final label = finderText(size: 11.5, weight: FontWeight.w600, color: const Color(0x99000000));
    final value = finderText(size: 11.5);
    Widget row(String k, String? v) => v == null
        ? const SizedBox.shrink()
        : Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SizedBox(width: 82, child: Text(k, textAlign: TextAlign.right, style: label)),
              const SizedBox(width: 8),
              Expanded(child: Text(v, style: value)),
            ]),
          );
    final size = info.totalSize == null
        ? 'Calculating…'
        : '${formatSize(info.totalSize!)}${info.totalSize! >= 1000 ? ' (${_group(info.totalSize!)} bytes)' : ''}'
            '${info.itemCount != null ? ' for ${info.itemCount} items' : ''}';
    return Transform.translate(
      offset: _drag,
      child: GlassSurface(
        borderRadius: BorderRadius.circular(14),
        tint: const Color(0xFFF2F2F5),
        child: SizedBox(
          width: 300,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            GestureDetector(
              onPanUpdate: (d) => setState(() => _drag += d.delta),
              child: Container(
                height: 34,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                color: const Color(0x00000000),
                child: Row(children: [
                  GestureDetector(
                    onTap: s.closeInfo,
                    child: Container(
                      width: 12,
                      height: 12,
                      decoration: const BoxDecoration(color: Color(0xFFFF5F57), shape: BoxShape.circle),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text('${e.displayName} Info',
                        overflow: TextOverflow.ellipsis, textAlign: TextAlign.center, style: finderText(size: 12.5, weight: FontWeight.w600)),
                  ),
                  const SizedBox(width: 22),
                ]),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Row(children: [
                  FileIcon(entry: e, size: 48),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(e.displayName, overflow: TextOverflow.ellipsis, style: finderText(weight: FontWeight.w700)),
                      Text(info.totalSize == null ? '' : formatSize(info.totalSize!), style: finderText(size: 11.5, color: const Color(0x8C000000))),
                    ]),
                  ),
                ]),
                const SizedBox(height: 10),
                Container(height: 1, color: const Color(0x14000000)),
                const SizedBox(height: 8),
                row('Kind:', kindLabel(e)),
                row('Size:', size),
                row('Where:', s.files.parentOf(e.path)),
                if (e.isLink) row('Original:', _linkTarget(e.path)),
                row('Modified:', formatDate(e.modified)),
                row('Opened:', info.accessed == null ? null : formatDate(info.accessed)),
                row('Type:', info.mime),
                row('Permissions:', info.permissions),
                if (!e.isDir && info.apps.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Container(height: 1, color: const Color(0x14000000)),
                  const SizedBox(height: 8),
                  Text('Open with:', style: label),
                  const SizedBox(height: 4),
                  Builder(
                    builder: (context) => GestureDetector(
                      onTap: () async {
                        final box = context.findRenderObject() as RenderBox;
                        final h = showGlassMenu(
                          context: context,
                          anchor: box.localToGlobal(Offset(0, box.size.height + 2)),
                          items: [for (var i = 0; i < info.apps.length && i < 14; i++) MenuAction('$i', info.apps[i].name, checked: info.apps[i] == info.openWith)],
                        );
                        final a = await h.result;
                        if (a != null) await s.setDefaultApp(info, info.apps[int.parse(a.id)]);
                      },
                      child: Container(
                        height: 26,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        decoration: BoxDecoration(color: const Color(0xFFFFFFFF), borderRadius: BorderRadius.circular(6), border: Border.all(color: const Color(0x22000000))),
                        child: Row(children: [
                          if (info.openWith != null) AppIcon(iconName: info.openWith!.icon, size: 16),
                          const SizedBox(width: 6),
                          Expanded(child: Text(info.openWith?.name ?? '—', overflow: TextOverflow.ellipsis, style: value)),
                          const Text('⌄', style: TextStyle(fontSize: 12, color: Color(0x99000000))),
                        ]),
                      ),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text('Use this application to open all documents like this one.', style: finderText(size: 10.5, color: const Color(0x8C000000))),
                ],
              ]),
            ),
          ]),
        ),
      ),
    );
  }

  static String _group(int n) {
    final s = n.toString();
    final b = StringBuffer();
    for (var i = 0; i < s.length; i++) {
      if (i > 0 && (s.length - i) % 3 == 0) b.write(',');
      b.write(s[i]);
    }
    return b.toString();
  }

  static String? _linkTarget(String path) {
    try {
      return Link(path).targetSync();
    } catch (_) {
      return null;
    }
  }
}
