import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:klara_core/klara_core.dart';
import 'package:klara_ui/klara_ui.dart';

import 'file_icon.dart';
import 'finder_service.dart';

/// Large preview of a file: the image itself, the beginning of a text
/// file, or the big icon with its kind.
class FilePreview extends StatelessWidget {
  const FilePreview({super.key, required this.entry, this.compact = false});

  final FileEntry entry;

  /// Smaller text for the Columns preview pane.
  final bool compact;

  static const _maxTextBytes = 64 * 1024;
  static const _maxImageBytes = 80 * 1000 * 1000;

  @override
  Widget build(BuildContext context) {
    final e = entry;
    final big = LayoutBuilder(builder: (context, c) {
      final s = math.min(256.0, math.min(c.maxWidth, c.maxHeight) * 0.8);
      return Center(child: AppIcon(iconName: iconNameFor(e), size: math.max(16, s)));
    });
    if (e.kind == FileKind.image && e.size <= _maxImageBytes) {
      if (e.extension == 'svg') {
        return SvgPicture.file(File(e.path), fit: BoxFit.contain, placeholderBuilder: (_) => big);
      }
      return LayoutBuilder(builder: (context, c) {
        final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1;
        final w = c.maxWidth.isFinite ? (c.maxWidth * dpr).round() : 1600;
        return Image.file(
          File(e.path),
          fit: BoxFit.contain,
          cacheWidth: math.max(64, math.min(w, 2400)),
          filterQuality: FilterQuality.medium,
          errorBuilder: (_, _, _) => big,
          frameBuilder: (_, child, frame, sync) => frame == null && !sync ? big : child,
        );
      });
    }
    if (e.kind == FileKind.text || e.kind == FileKind.code) {
      return FutureBuilder<String?>(
        future: _readHead(e.path),
        builder: (context, snap) {
          final text = snap.data;
          if (text == null) return snap.connectionState == ConnectionState.done ? big : const SizedBox();
          return Container(
            decoration: BoxDecoration(
              color: const Color(0xFFFFFFFF),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: const Color(0x1A000000)),
            ),
            padding: EdgeInsets.all(compact ? 8 : 14),
            child: SingleChildScrollView(
              child: Text(
                text,
                style: KlaraTokens.text.copyWith(
                  fontFamily: 'Consolas',
                  fontFamilyFallback: const ['Menlo', 'DejaVu Sans Mono', 'Noto Sans Mono', 'monospace'],
                  fontSize: compact ? 9.5 : 12.5,
                  height: 1.35,
                  color: const Color(0xD9000000),
                ),
              ),
            ),
          );
        },
      );
    }
    return big;
  }

  static Future<String?> _readHead(String path) async {
    try {
      final f = File(path);
      final len = await f.length();
      final raf = await f.open();
      try {
        final bytes = await raf.read(math.min(len, _maxTextBytes));
        // Binary file disguised as text: give up.
        if (bytes.take(4096).where((b) => b == 0).isNotEmpty) return null;
        final s = utf8.decode(bytes, allowMalformed: true);
        return len > _maxTextBytes ? '$s\n…' : s;
      } finally {
        await raf.close();
      }
    } catch (_) {
      return null;
    }
  }
}

/// The Quick Look panel: floating glass panel above the windows.
/// Space / Esc close it, arrow keys step through the items.
class QuickLookOverlay extends StatelessWidget {
  const QuickLookOverlay({super.key, required this.service});

  final FinderService service;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: service,
      builder: (context, _) {
        final q = service.quickLook;
        return AnimatedSwitcher(
          duration: KlaraTokens.medium,
          switchInCurve: Curves.easeOutBack,
          switchOutCurve: Curves.easeInCubic,
          transitionBuilder: (child, a) => FadeTransition(
            opacity: a,
            child: ScaleTransition(scale: Tween(begin: 0.88, end: 1.0).animate(a), child: child),
          ),
          child: q == null
              ? const SizedBox.shrink(key: ValueKey('ql-none'))
              : _Panel(key: const ValueKey('ql'), service: service, state: q),
        );
      },
    );
  }
}

class _Panel extends StatelessWidget {
  const _Panel({super.key, required this.service, required this.state});

  final FinderService service;
  final QuickLookState state;

  @override
  Widget build(BuildContext context) {
    final e = state.current;
    return LayoutBuilder(builder: (context, c) {
      final w = math.min(c.maxWidth * 0.72, 960.0);
      final h = math.min(c.maxHeight * 0.74, 700.0);
      return Center(
        child: SizedBox(
          width: w,
          height: h,
          child: GlassSurface(
            borderRadius: BorderRadius.circular(18),
            elevation: 2,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  height: 44,
                  child: Row(children: [
                    const SizedBox(width: 10),
                    _RoundButton(glyph: Glyph.close, onTap: service.closeQuickLook),
                    if (state.items.length > 1) ...[
                      const SizedBox(width: 6),
                      _RoundButton(glyph: Glyph.back, onTap: () => service.stepQuickLook(-1)),
                      _RoundButton(glyph: Glyph.forward, onTap: () => service.stepQuickLook(1)),
                    ],
                    Expanded(
                      child: Text(
                        e.name,
                        textAlign: TextAlign.center,
                        overflow: TextOverflow.ellipsis,
                        style: finderText(size: 13.5, weight: FontWeight.w600),
                      ),
                    ),
                    SizedBox(
                      width: state.items.length > 1 ? 110 : 44,
                      child: state.items.length > 1
                          ? Text(
                              '${state.index + 1} of ${state.items.length}',
                              textAlign: TextAlign.right,
                              style: finderText(size: 11.5, color: const Color(0x8C000000)),
                            )
                          : null,
                    ),
                    const SizedBox(width: 14),
                  ]),
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: AnimatedSwitcher(
                      duration: KlaraTokens.fast,
                      child: FilePreview(key: ValueKey(e.path), entry: e),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Text(
                    [
                      kindLabel(e),
                      if (!e.isDir) formatSize(e.size),
                      'Modified ${formatDate(e.modified)}',
                      if (e.kind == FileKind.appImage) 'Installation arrives with Pod orchestration',
                    ].join('  ·  '),
                    textAlign: TextAlign.center,
                    style: finderText(size: 11.5, color: const Color(0x8C000000)),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    });
  }
}

class _RoundButton extends StatefulWidget {
  const _RoundButton({required this.glyph, required this.onTap});

  final Glyph glyph;
  final VoidCallback onTap;

  @override
  State<_RoundButton> createState() => _RoundButtonState();
}

class _RoundButtonState extends State<_RoundButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) => MouseRegion(
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          onTap: widget.onTap,
          child: Container(
            width: 26,
            height: 26,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: _hover ? const Color(0x1F000000) : const Color(0x0D000000),
            ),
            child: GlyphIcon(widget.glyph, size: 12),
          ),
        ),
      );
}
