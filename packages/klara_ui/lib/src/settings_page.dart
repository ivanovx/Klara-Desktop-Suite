import 'package:flutter/widgets.dart';
import 'package:klara_core/klara_core.dart';

import 'controls.dart';
import 'glass_menu.dart';
import 'tokens.dart';

const _muted = Color(0x8C000000);

/// Pieces of a System Settings page.
class SettingsTitle extends StatelessWidget {
  const SettingsTitle(this.text, {super.key});
  final String text;
  @override
  Widget build(BuildContext context) => Padding(padding: const EdgeInsets.only(bottom: 14), child: Text(text, style: uiText(size: 17, weight: FontWeight.w700)));
}

class SettingsNote extends StatelessWidget {
  const SettingsNote(this.text, {super.key});
  final String text;
  @override
  Widget build(BuildContext context) => Padding(padding: const EdgeInsets.only(bottom: 14), child: Text.rich(symbolText(text), style: uiText(size: 11.5, color: _muted)));
}

/// A white card with a line between the rows.
class SettingsGroup extends StatelessWidget {
  const SettingsGroup({super.key, required this.children});
  final List<Widget> children;
  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.only(bottom: 14),
        decoration: BoxDecoration(color: const Color(0xFFFFFFFF), borderRadius: BorderRadius.circular(10), border: Border.all(color: const Color(0x14000000))),
        child: Column(children: [
          for (final (i, r) in children.indexed) ...[
            if (i > 0) const Padding(padding: EdgeInsets.symmetric(horizontal: 12), child: SizedBox(height: 1, child: ColoredBox(color: Color(0x14000000), child: SizedBox.expand()))),
            Padding(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9), child: r),
          ],
        ]),
      );
}

class SettingsRow extends StatelessWidget {
  const SettingsRow(this.label, this.trailing, {super.key, this.hint});
  final String label;
  final Widget trailing;
  final String? hint;
  @override
  Widget build(BuildContext context) => Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label, style: uiText()),
            if (hint != null) Text.rich(symbolText(hint!), style: uiText(size: 11, color: _muted)),
          ]),
        ),
        const SizedBox(width: 12),
        trailing,
      ]);
}

/// A button with the current choice; a menu of the others opens below.
class KlaraChoice<T> extends StatelessWidget {
  const KlaraChoice({super.key, required this.value, required this.choices, required this.onChanged});

  final T value;
  final Map<T, String> choices;
  final ValueChanged<T>? onChanged;

  @override
  Widget build(BuildContext context) => KlaraButton(
        '${choices[value] ?? ''}  ▾',
        onTap: onChanged == null
            ? null
            : () async {
                final box = context.findRenderObject()! as RenderBox;
                final keys = choices.keys.toList();
                final pick = await showGlassMenu(
                  context: context,
                  anchor: box.localToGlobal(Offset(box.size.width, box.size.height + 4)),
                  align: GlassMenuAlign.end,
                  items: [for (final (i, k) in keys.indexed) MenuAction('$i', choices[k]!, checked: k == value)],
                ).result;
                if (pick != null) onChanged!(keys[int.parse(pick.id)]);
              },
      );
}

/// A sheet to find one of many (time zones, keyboard layouts).
class KlaraPicker<T> extends StatefulWidget {
  const KlaraPicker({super.key, required this.title, required this.items, required this.label, required this.onPick, required this.onCancel, this.button = 'Choose'});

  final String title;
  final Future<List<T>> items;
  final String Function(T) label;
  final ValueChanged<T> onPick;
  final VoidCallback onCancel;
  final String button;

  @override
  State<KlaraPicker<T>> createState() => _KlaraPickerState<T>();
}

class _KlaraPickerState<T> extends State<KlaraPicker<T>> {
  final _search = TextEditingController();
  List<T>? _all;
  T? _picked;
  String? _error;

  @override
  void initState() {
    super.initState();
    widget.items.then((l) {
      if (mounted) setState(() => _all = l);
    }, onError: (Object e) {
      if (mounted) setState(() => _error = 'The list could not be read.');
    });
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _done() {
    final p = _picked;
    if (p != null) widget.onPick(p);
  }

  @override
  Widget build(BuildContext context) {
    final words = _search.text.toLowerCase().split(RegExp(r'\s+'));
    final found = [
      for (final x in _all ?? const [])
        if (words.every(widget.label(x as T).toLowerCase().contains)) x,
    ];
    return KlaraSheet(
      title: widget.title,
      hasFields: true,
      onCancel: widget.onCancel,
      onSubmit: _done,
      buttons: [
        KlaraButton('Cancel', onTap: widget.onCancel),
        KlaraButton(widget.button, primary: true, onTap: _picked == null ? null : _done),
      ],
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        KlaraField(
          controller: _search,
          placeholder: 'Search',
          autofocus: true,
          onChanged: (_) => setState(() => _picked = null),
          onSubmitted: (_) {
            if (_picked == null && found.length == 1) _picked = found.first;
            _done();
          },
        ),
        const SizedBox(height: 8),
        Container(
          height: 230,
          decoration: BoxDecoration(color: const Color(0xFFFFFFFF), borderRadius: BorderRadius.circular(8), border: Border.all(color: const Color(0x1F000000))),
          child: found.isEmpty
              ? Center(child: Text(_error ?? (_all == null ? 'Reading…' : 'Nothing found'), style: uiText(color: _muted)))
              : ListView.builder(
                  padding: const EdgeInsets.all(4),
                  itemExtent: 25,
                  itemCount: found.length,
                  itemBuilder: (_, i) {
                    final x = found[i], on = x == _picked;
                    return GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => setState(() => _picked = x),
                      onDoubleTap: () => widget.onPick(x),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        alignment: Alignment.centerLeft,
                        decoration: BoxDecoration(color: on ? KlaraTokens.accent : null, borderRadius: BorderRadius.circular(5)),
                        child: Text(widget.label(x), maxLines: 1, overflow: TextOverflow.ellipsis, style: uiText(color: on ? const Color(0xFFFFFFFF) : const Color(0xE0000000))),
                      ),
                    );
                  },
                ),
        ),
      ]),
    );
  }
}
