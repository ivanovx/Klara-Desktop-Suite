import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:klara_applets/klara_applets.dart';

import 'media.dart';

/// What is playing, with its controls.
class MediaApplet extends AppletBase {
  MediaApplet(this.media) : super([media]);

  final MediaService media;

  @override
  String get id => 'media';
  @override
  String get name => 'Now Playing';
  @override
  bool get available => media.current != null;
  @override
  String? get unavailableReason => available ? null : 'Nothing is playing.';
  @override
  bool get active => media.current?.playing ?? false;
  @override
  bool get hasTile => true;
  @override
  bool get wideTile => true;

  @override
  Widget buildIcon(BuildContext context, AppletStyle style) => GlyphIcon(AppletGlyph.music, color: style.color);

  @override
  Widget buildTile(BuildContext context, VoidCallback open) => switch (media.current) {
        final p? => _PlayerRow(player: p, run: run, onOpen: open),
        null => const SizedBox.shrink(),
      };

  @override
  Widget buildContent(BuildContext context, VoidCallback close) {
    final all = media.players;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (all.isEmpty) const PanelNote('Nothing is playing.'),
      for (final p in all)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
          child: _PlayerRow(
            player: p,
            run: run,
            onOpen: !p.canRaise
                ? null
                : () {
                    close();
                    run(p.raise);
                  },
          ),
        ),
    ]);
  }

  /// The media keys. True when [e] was one.
  bool handleKey(KeyEvent e) {
    final p = media.current;
    final act = switch (e.logicalKey) {
      LogicalKeyboardKey.mediaPlayPause || LogicalKeyboardKey.mediaPlay || LogicalKeyboardKey.mediaPause => p?.playPause,
      LogicalKeyboardKey.mediaTrackNext => p?.next,
      LogicalKeyboardKey.mediaTrackPrevious => p?.previous,
      LogicalKeyboardKey.mediaStop => p?.stop,
      _ => null,
    };
    if (act == null) return false;
    if (e is KeyDownEvent) run(act);
    return true;
  }
}

class _PlayerRow extends StatelessWidget {
  const _PlayerRow({required this.player, required this.run, this.onOpen});

  final MediaPlayer player;
  final Future<bool> Function(Future<void> Function()) run;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final c = PanelColors.of(context);
    final p = player;
    final cover = p.cover;
    final by = [p.artist, if (p.artist.isEmpty) p.album, if (p.artist.isEmpty && p.album.isEmpty) p.name].firstWhere((s) => s.isNotEmpty, orElse: () => '');
    final note = ColoredBox(color: c.fill, child: Center(child: GlyphIcon(AppletGlyph.music, color: c.muted, size: 18)));
    Widget button(AppletGlyph g, String label, Future<void> Function() act, bool can) => Semantics(
          button: true,
          label: label,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: can ? () => run(act) : null,
            child: Padding(padding: const EdgeInsets.all(6), child: Opacity(opacity: can ? 1 : 0.3, child: GlyphIcon(g, color: c.text, size: 14))),
          ),
        );
    return Row(children: [
      Expanded(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onOpen,
          child: Row(children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: SizedBox.square(dimension: 40, child: cover == null ? note : Image.file(File(cover), fit: BoxFit.cover, cacheHeight: 96, errorBuilder: (_, _, _) => note)),
            ),
            const SizedBox(width: 9),
            Expanded(
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(p.title.isEmpty ? p.name : p.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: c.style(weight: FontWeight.w600)),
                if (by.isNotEmpty) Text(by, maxLines: 1, overflow: TextOverflow.ellipsis, style: c.style(size: 11.5, color: c.muted)),
              ]),
            ),
          ]),
        ),
      ),
      button(AppletGlyph.previous, 'Previous', p.previous, p.canPrevious),
      button(p.playing ? AppletGlyph.pause : AppletGlyph.play, p.playing ? 'Pause' : 'Play', p.playPause, p.canPlay),
      button(AppletGlyph.next, 'Next', p.next, p.canNext),
    ]);
  }
}
