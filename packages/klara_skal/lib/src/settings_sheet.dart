import 'package:flutter/widgets.dart';
import 'package:klara_ui/klara_ui.dart';
import 'package:klara_vt/klara_vt.dart';

import 'profile.dart';

/// ⌘, — how every terminal looks.
class SkalSettingsSheet extends StatelessWidget {
  const SkalSettingsSheet({super.key, required this.settings, required this.onDone});

  final SkalSettings settings;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: settings,
        builder: (context, _) => KlaraSheet(
          solid: true,
          title: 'Skal Settings',
          width: 420,
          onCancel: onDone,
          onSubmit: onDone,
          buttons: [KlaraButton('Done', primary: true, onTap: onDone)],
          child: Column(children: [
            Wrap(spacing: 12, runSpacing: 10, alignment: WrapAlignment.center, children: [
              for (final p in SkalProfile.all) _Card(p, chosen: settings.profile == p, onTap: () => settings.profile = p),
            ]),
            const SizedBox(height: 16),
            _row('Font size', [
              KlaraButton('−', onTap: settings.fontSize > SkalSettings.minFont ? () => settings.fontSize -= 1 : null),
              SizedBox(width: 44, child: Text('${settings.fontSize.round()}', textAlign: TextAlign.center, style: uiText())),
              KlaraButton('+', onTap: settings.fontSize < SkalSettings.maxFont ? () => settings.fontSize += 1 : null),
            ]),
            const SizedBox(height: 10),
            _row('Cursor', [
              for (final (t, name) in const [(TerminalCursorType.block, 'Block'), (TerminalCursorType.verticalBar, 'Bar'), (TerminalCursorType.underline, 'Underline')])
                Padding(
                  padding: const EdgeInsets.only(left: 6),
                  child: KlaraButton(name, primary: settings.cursor == t, onTap: () => settings.cursor = t),
                ),
            ]),
          ]),
        ),
      );

  Widget _row(String label, List<Widget> trailing) => Row(children: [Expanded(child: Text(label, textAlign: TextAlign.left, style: uiText())), ...trailing]);
}

class _Card extends StatelessWidget {
  const _Card(this.profile, {required this.chosen, required this.onTap});

  final SkalProfile profile;
  final bool chosen;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = profile.theme;
    TextSpan s(String text, Color c) => TextSpan(text: text, style: TextStyle(color: c));
    return Semantics(
      button: true,
      selected: chosen,
      child: GestureDetector(
        onTap: onTap,
        child: Column(children: [
          Container(
            width: 108,
            height: 62,
            padding: const EdgeInsets.all(7),
            decoration: BoxDecoration(
              color: t.background,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: chosen ? KlaraTokens.accent : const Color(0x33000000), width: chosen ? 2.5 : 1),
            ),
            child: Text.rich(
              TextSpan(children: [
                s('~ ', t.blue),
                s('ls\n', t.foreground),
                s('src ', t.cyan),
                s('run ', t.green),
                s('a.zip\n', t.red),
                s('~ ', t.blue),
                s('█', t.cursor),
              ]),
              style: const TextStyle(fontFamily: 'Skal Mono', package: 'klara_skal', fontSize: 10, height: 1.4),
            ),
          ),
          const SizedBox(height: 4),
          Text(profile.name, style: uiText(size: 11.5, weight: chosen ? FontWeight.w600 : FontWeight.w400)),
        ]),
      ),
    );
  }
}
