import 'package:flutter/widgets.dart';
import 'package:klara_core/klara_core.dart';
import 'package:klara_ui/klara_ui.dart';

import 'wallpaper.dart';

/// The Spaces bar at the top of Mission Control: one miniature per
/// Space (click to switch, drop a window on it to move the window there,
/// hover × to remove) and a + button to add one.
class SpacesBar extends StatelessWidget {
  const SpacesBar({super.key, required this.shell});

  final ShellController shell;

  static const thumbHeight = 92.0;

  @override
  Widget build(BuildContext context) {
    final screen = shell.screenSize;
    final w = thumbHeight * screen.width / screen.height;
    return SizedBox(
      height: thumbHeight + 34,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          for (var i = 0; i < shell.spaceCount; i++)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: _SpaceThumb(shell: shell, index: i, size: Size(w, thumbHeight)),
            ),
          const SizedBox(width: 6),
          _AddButton(onTap: shell.addSpace, enabled: shell.spaceCount < 16),
        ],
      ),
    );
  }
}

class _SpaceThumb extends StatefulWidget {
  const _SpaceThumb({required this.shell, required this.index, required this.size});

  final ShellController shell;
  final int index;
  final Size size;

  @override
  State<_SpaceThumb> createState() => _SpaceThumbState();
}

class _SpaceThumbState extends State<_SpaceThumb> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final shell = widget.shell;
    final pictures = ShellAnchorsScope.maybeOf(context)?.pictures;
    final current = shell.currentSpace == widget.index;
    final scale = widget.size.width / shell.screenSize.width;
    final wins = [
      for (final w in shell.windows)
        if (w.space == widget.index && !w.minimized) w,
    ];
    return DragTarget<int>(
      onWillAcceptWithDetails: (d) => shell.windowById(d.data)?.space != widget.index,
      onAcceptWithDetails: (d) => shell.moveWindowToSpace(d.data, widget.index),
      builder: (context, candidates, _) {
        final dropping = candidates.isNotEmpty;
        return MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => setState(() => _hover = true),
          onExit: (_) => setState(() => _hover = false),
          child: GestureDetector(
            onTap: () => shell.switchSpace(widget.index),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Stack(
                  clipBehavior: Clip.none,
                  children: [
                    AnimatedContainer(
                      duration: KlaraTokens.fast,
                      width: widget.size.width,
                      height: widget.size.height,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: dropping
                              ? KlaraTokens.accent
                              : (current ? const Color(0xFFFFFFFF) : const Color(0x55FFFFFF)),
                          width: dropping || current ? 2.5 : 1,
                        ),
                        boxShadow: const [BoxShadow(color: Color(0x40000000), blurRadius: 12, offset: Offset(0, 4))],
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(7),
                        child: Stack(children: [
                          const Positioned.fill(child: KlaraWallpaper()),
                          for (final w in wins)
                            Positioned(
                              left: w.rect.left * scale,
                              top: w.rect.top * scale,
                              width: w.rect.width * scale,
                              height: w.rect.height * scale,
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  color: const Color(0xF2FBFBFD),
                                  borderRadius: BorderRadius.circular(2),
                                  boxShadow: const [BoxShadow(color: Color(0x33000000), blurRadius: 3)],
                                ),
                                child: pictures == null
                                    ? null
                                    : ListenableBuilder(
                                        listenable: pictures,
                                        builder: (context, _) => ClipRRect(
                                          borderRadius: BorderRadius.circular(2),
                                          child: RawImage(image: pictures[w.id], fit: BoxFit.fill, filterQuality: FilterQuality.medium),
                                        ),
                                      ),
                              ),
                            ),
                        ]),
                      ),
                    ),
                    if (_hover && shell.spaceCount > 1)
                      Positioned(
                        left: -8,
                        top: -8,
                        child: GestureDetector(
                          onTap: () => shell.removeSpace(widget.index),
                          child: Container(
                            width: 20,
                            height: 20,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: const Color(0xEE3A3A3C),
                              border: Border.all(color: const Color(0x66FFFFFF), width: 0.5),
                            ),
                            child: const Text(
                              '×',
                              style: TextStyle(fontSize: 14, height: 1, color: Color(0xFFFFFFFF), decoration: TextDecoration.none),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  'Desktop ${widget.index + 1}',
                  style: KlaraTokens.text.copyWith(
                    fontSize: 12,
                    fontWeight: current ? FontWeight.w600 : FontWeight.w500,
                    color: const Color(0xFFFFFFFF),
                    shadows: KlaraTokens.textOnWallpaperShadow,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _AddButton extends StatefulWidget {
  const _AddButton({required this.onTap, required this.enabled});

  final VoidCallback onTap;
  final bool enabled;

  @override
  State<_AddButton> createState() => _AddButtonState();
}

class _AddButtonState extends State<_AddButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) => MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          onTap: widget.enabled ? widget.onTap : null,
          child: Padding(
            padding: const EdgeInsets.only(bottom: 26),
            child: AnimatedContainer(
              duration: KlaraTokens.fast,
              width: 44,
              height: 44,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: _hover ? const Color(0x55FFFFFF) : const Color(0x33FFFFFF),
                border: Border.all(color: const Color(0x66FFFFFF), width: 0.5),
              ),
              child: const Text(
                '+',
                style: TextStyle(fontSize: 24, height: 1, color: Color(0xFFFFFFFF), decoration: TextDecoration.none),
              ),
            ),
          ),
        ),
      );
}
