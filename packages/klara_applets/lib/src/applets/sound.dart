import 'package:flutter/widgets.dart';

import '../applet.dart';
import '../glyphs.dart';
import '../panel.dart';
import '../services/audio.dart';

class SoundApplet extends AppletBase {
  SoundApplet(this.audio) : super([audio]);

  final AudioService audio;

  @override
  String get id => 'sound';
  @override
  String get name => 'Sound';
  @override
  bool get available => audio.running && audio.output != null;
  @override
  String? get unavailableReason => audio.running ? 'There is nothing to play sound on.' : 'PipeWire or PulseAudio is not running.';
  @override
  String? get settingsPage => 'sound';
  @override
  bool get hasTile => true;
  @override
  bool get wideTile => true;

  bool get muted => audio.output?.muted ?? false;
  double get level => muted ? 0 : audio.output?.level ?? 0;
  AppletGlyph glyphFor(double level) => level == 0 ? AppletGlyph.speakerOff : AppletGlyph.speaker;
  AppletGlyph get glyph => glyphFor(level);

  Future<void> setLevel(double v) => run(() async {
        final d = audio.output;
        if (d == null) return;
        await audio.setLevel(d, v);
        // Turning it up is also how one unmutes.
        if (audio.output case final now? when now.muted && v > 0) await audio.setMuted(now, false);
      });

  void toggleMuted() {
    final d = audio.output;
    if (d != null) run(() => audio.setMuted(d, !d.muted));
  }

  /// Volume keys and the wheel: a sixteenth at a time.
  Future<void> step(int by, {bool showLevel = true}) async {
    if (!available) return;
    final v = (((audio.output!.level * 16).round() + by) / 16).clamp(0.0, 1.0);
    if (showLevel) host.showLevel(v == 0 ? AppletGlyph.speakerOff : AppletGlyph.speaker, v);
    await setLevel(v);
  }

  @override
  void onScroll(double steps) => step(steps > 0 ? 1 : -1, showLevel: false);

  @override
  Widget buildIcon(BuildContext context, AppletStyle style) => GlyphIcon(glyph, color: style.color, level: level);

  Widget _slider() => PanelSlider(glyph: glyph, value: level, onChanged: setLevel, onGlyph: toggleMuted);

  @override
  Widget buildTile(BuildContext context, VoidCallback open) => TitledSlider(title: name, onOpen: open, slider: _slider());

  @override
  Widget buildContent(BuildContext context, VoidCallback close) {
    Widget row(AudioDevice d, AudioDevice? used, {bool input = false}) => PanelRow(
          glyph: input ? AppletGlyph.microphone : (RegExp('headphone|headset', caseSensitive: false).hasMatch('${d.name} ${d.description}') ? AppletGlyph.headphones : AppletGlyph.speaker),
          on: d.index == used?.index,
          title: d.description,
          onTap: () => run(() => audio.use(d, input: input)),
        );
    final mic = audio.input;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _slider(),
      const PanelSection('Output'),
      for (final d in audio.outputs) row(d, audio.output),
      if (mic != null) ...[
        const PanelSection('Input'),
        for (final d in audio.inputs) row(d, mic, input: true),
        PanelSlider(
          glyph: AppletGlyph.microphone,
          value: mic.muted ? 0 : mic.level,
          onChanged: (v) => run(() async {
            await audio.setLevel(mic, v, input: true);
            if (audio.input case final now? when now.muted && v > 0) await audio.setMuted(now, false, input: true);
          }),
          onGlyph: () => run(() => audio.setMuted(mic, !mic.muted, input: true)),
        ),
      ],
    ]);
  }
}

/// A slider in Control Centre; its title opens the applet.
class TitledSlider extends StatelessWidget {
  const TitledSlider({super.key, required this.title, required this.onOpen, required this.slider});

  final String title;
  final VoidCallback onOpen;
  final Widget slider;

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onOpen,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 2, 10, 2),
            child: Text(title, style: PanelColors.of(context).style(size: 12.5, weight: FontWeight.w600)),
          ),
        ),
        slider,
      ]);
}
