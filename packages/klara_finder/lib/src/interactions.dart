import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:klara_core/klara_core.dart';
import 'package:klara_ui/klara_ui.dart';

import 'file_icon.dart';
import 'finder_service.dart';
import 'finder_state.dart';

/// Whether ⌥ is held: a drop copies instead of moving.
bool get optionHeld => HardwareKeyboard.instance.isAltPressed;

/// Makes [child] draggable as the current selection (Finder windows and the
/// desktop). [selection] is read when the drag starts, after the pointer-down
/// has selected the item.
class FileDraggable extends StatelessWidget {
  const FileDraggable({
    super.key,
    required this.entry,
    required this.selection,
    required this.source,
    required this.child,
    this.feedback,
    this.onDragStarted,
    this.onDragEnd,
  });

  final FileEntry entry;
  final List<FileEntry> Function() selection;
  final String source;
  final Widget child;

  /// Drag image; default: the icon with a count badge.
  final Widget? feedback;
  final VoidCallback? onDragStarted;
  final void Function(DraggableDetails)? onDragEnd;

  @override
  Widget build(BuildContext context) {
    final sel = selection();
    final items = sel.any((e) => e.path == entry.path) ? sel : [entry];
    return Draggable<FileDrag>(
      data: FileDrag([for (final e in items) e.path], source: source),
      dragAnchorStrategy: feedback == null ? pointerDragAnchorStrategy : childDragAnchorStrategy,
      feedback: feedback ?? DragBadge(entries: items),
      childWhenDragging: Opacity(opacity: 0.45, child: child),
      onDragStarted: onDragStarted,
      onDragEnd: onDragEnd,
      child: child,
    );
  }
}

/// The default drag image: the first icon, a stack hint and a red count.
class DragBadge extends StatelessWidget {
  const DragBadge({super.key, required this.entries});

  final List<FileEntry> entries;

  @override
  Widget build(BuildContext context) {
    return Transform.translate(
      offset: const Offset(-28, -28),
      child: Opacity(
        opacity: 0.85,
        child: SizedBox(
          width: 76,
          height: 64,
          child: Stack(clipBehavior: Clip.none, children: [
            if (entries.length > 1)
              Positioned(left: 8, top: 4, child: FileIcon(entry: entries[1], size: 52, thumbnail: false)),
            Positioned(left: 2, top: 8, child: FileIcon(entry: entries.first, size: 52)),
            if (entries.length > 1)
              Positioned(
                right: 2,
                top: 0,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                  decoration: BoxDecoration(color: const Color(0xFFFF3B30), borderRadius: BorderRadius.circular(10)),
                  child: Text('${entries.length}',
                      style: finderText(size: 12, weight: FontWeight.w600, color: const Color(0xFFFFFFFF))),
                ),
              ),
          ]),
        ),
      ),
    );
  }
}

/// Accepts dropped files into [dir] (a folder item, a window background,
/// a sidebar place). [builder] gets whether a drag hovers over it.
class FolderDropTarget extends StatelessWidget {
  const FolderDropTarget({
    super.key,
    required this.service,
    required this.dir,
    required this.builder,
    this.onDropHere,
  });

  final FinderService service;
  final String? dir;
  final Widget Function(BuildContext context, bool hovering) builder;

  /// Custom handling (the desktop repositions its own icons).
  final bool Function(DragTargetDetails<FileDrag> details)? onDropHere;

  bool _accepts(FileDrag d) {
    final target = dir;
    if (target == null || d.paths.isEmpty) return false;
    for (final p in d.paths) {
      // Not onto itself or into its own subtree.
      if (target == p || target.startsWith('$p/')) return false;
    }
    if (service.inTrash(target) && !service.isTrash(target)) return false;
    return true;
  }

  @override
  Widget build(BuildContext context) {
    return DragTarget<FileDrag>(
      onWillAcceptWithDetails: (d) => _accepts(d.data),
      onAcceptWithDetails: (d) {
        if (onDropHere?.call(d) ?? false) return;
        service.drop(d.data.paths, dir!, copy: optionHeld);
      },
      builder: (context, candidates, _) => builder(context, candidates.isNotEmpty),
    );
  }
}

/// In-place name editor (Return commits, Esc cancels, click away commits).
/// The base name is pre-selected, without the extension, like Finder.
class RenameField extends StatefulWidget {
  const RenameField({
    super.key,
    required this.entry,
    required this.onCommit,
    required this.onCancel,
    this.center = true,
    this.style,
  });

  final FileEntry entry;

  /// Returns false to keep editing (name refused).
  final Future<bool> Function(String name) onCommit;
  final VoidCallback onCancel;
  final bool center;
  final TextStyle? style;

  @override
  State<RenameField> createState() => _RenameFieldState();
}

class _RenameFieldState extends State<RenameField> {
  late final TextEditingController _text = TextEditingController(text: widget.entry.name);
  final FocusNode _focus = FocusNode();
  bool _done = false;

  @override
  void initState() {
    super.initState();
    final (stem, _) = FileOps.splitExt(widget.entry.name, isDir: widget.entry.isDir);
    _text.selection = TextSelection(baseOffset: 0, extentOffset: stem.length);
    _focus.addListener(() {
      if (!_focus.hasFocus) _commit();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  Future<void> _commit() async {
    if (_done) return;
    _done = true;
    final ok = await widget.onCommit(_text.text);
    if (!ok && mounted) {
      _done = false;
      _focus.requestFocus();
    }
  }

  void _cancel() {
    if (_done) return;
    _done = true;
    widget.onCancel();
  }

  @override
  void dispose() {
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final style = widget.style ?? finderText(size: 12);
    return Focus(
      onKeyEvent: (node, event) {
        if (event is KeyUpEvent) return KeyEventResult.ignored;
        if (event.logicalKey == LogicalKeyboardKey.escape) {
          _cancel();
          return KeyEventResult.handled;
        }
        if (event.logicalKey == LogicalKeyboardKey.enter || event.logicalKey == LogicalKeyboardKey.numpadEnter) {
          _commit();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 1),
        decoration: BoxDecoration(
          color: const Color(0xFFFFFFFF),
          borderRadius: BorderRadius.circular(3),
          border: Border.all(color: KlaraTokens.accent, width: 2),
        ),
        child: IntrinsicWidth(
          child: EditableText(
            controller: _text,
            focusNode: _focus,
            style: style.copyWith(color: const Color(0xE0000000)),
            cursorColor: KlaraTokens.accent,
            backgroundCursorColor: const Color(0x33000000),
            selectionColor: KlaraTokens.accent.withValues(alpha: 0.3),
            textAlign: widget.center ? TextAlign.center : TextAlign.left,
            maxLines: 1,
            // Keep the stem selected, not the whole name.
            selectAllOnFocus: false,
            onSubmitted: (_) => _commit(),
          ),
        ),
      ),
    );
  }
}

/// Opens the Finder context menu for [sel] (or the background of [dir]) at
/// [global] and runs the chosen action. "Open With…" opens a second menu
/// with the apps that can open the selection.
Future<void> showFinderContextMenu({
  required BuildContext context,
  required FinderService service,
  required Offset global,
  required List<FileEntry> sel,
  required String dir,
  FinderWindowState? window,
  bool onDesktop = false,
}) async {
  final handle = showGlassMenu(
    context: context,
    anchor: global,
    items: service.contextMenu(sel, dir, onDesktop: onDesktop),
  );
  final action = await handle.result;
  if (action == null || !context.mounted) return;
  if (action.id == 'open_with') {
    final apps = service.appsForEntries(sel).take(12).toList();
    final h2 = showGlassMenu(
      context: context,
      anchor: global,
      items: [
        for (var i = 0; i < apps.length; i++) MenuAction('app:$i', i == 0 ? '${apps[i].name} (default)' : apps[i].name),
      ],
    );
    final pick = await h2.result;
    if (pick == null) return;
    await service.openWith(apps[int.parse(pick.id.substring(4))], sel);
    return;
  }
  service.contextAction(action.id, sel, dir, window: window);
}
