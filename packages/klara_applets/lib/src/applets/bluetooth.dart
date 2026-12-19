import 'package:flutter/widgets.dart';
import 'package:klara_ui/klara_ui.dart';

import '../applet.dart';
import '../glyphs.dart';
import '../panel.dart';
import '../services/bluetooth.dart';

class BluetoothApplet extends AppletBase {
  BluetoothApplet(this.bluetooth) : super([bluetooth]) {
    bluetooth.onQuestion = () {
      if (!isOpen) host.openPanel(id);
    };
  }

  final BluetoothService bluetooth;
  String? _busyWith, _details;

  @override
  String get id => 'bluetooth';
  @override
  String get name => 'Bluetooth';
  @override
  bool get available => bluetooth.hasAdapter;
  @override
  String? get unavailableReason => 'No Bluetooth adapter, or the bluetooth service is not running.';
  @override
  bool get active => bluetooth.devices.any((d) => d.connected);
  @override
  String? get settingsPage => 'bluetooth';
  @override
  bool get hasTile => true;
  @override
  (bool, ValueChanged<bool>)? get mainSwitch => (bluetooth.enabled, setEnabled);

  void setEnabled(bool on) => run(() async {
        await bluetooth.setEnabled(on);
        if (on && isOpen) await bluetooth.startScan();
      });

  AppletGlyph get glyph => bluetooth.enabled ? AppletGlyph.bluetooth : AppletGlyph.bluetoothOff;

  String get status {
    if (!bluetooth.enabled) return 'Off';
    final on = bluetooth.devices.where((d) => d.connected).toList();
    return switch (on.length) { 0 => 'On', 1 => on.first.name, final n => '$n devices' };
  }

  static AppletGlyph glyphOf(BluetoothDevice d) => switch (d.kind) {
        final k when k.startsWith('audio-head') => AppletGlyph.headphones,
        final k when k.startsWith('audio') => AppletGlyph.speaker,
        final k when k.startsWith('input-keyboard') => AppletGlyph.keyboard,
        'computer' => AppletGlyph.device,
        _ => AppletGlyph.bluetooth,
      };

  @override
  void onOpened() {
    super.onOpened();
    bluetooth.startScan();
  }

  @override
  void onClosed() {
    super.onClosed();
    bluetooth.stopScan();
    _details = null;
  }

  Future<void> toggleDevice(BluetoothDevice d) async {
    _busyWith = d.path;
    await run(() => d.connected ? bluetooth.disconnect(d) : bluetooth.connect(d));
    _busyWith = null;
    changed();
  }

  @override
  Widget buildIcon(BuildContext context, AppletStyle style) => GlyphIcon(glyph, color: style.color);

  @override
  Widget buildTile(BuildContext context, VoidCallback open) =>
      PanelTile(glyph: glyph, on: bluetooth.enabled, title: name, subtitle: status, onToggle: () => setEnabled(!bluetooth.enabled), onOpen: open);

  @override
  Widget buildContent(BuildContext context, VoidCallback close) {
    final q = bluetooth.question;
    if (q != null) return PairingView(key: ObjectKey(q), question: q);
    if (!bluetooth.enabled) return const PanelNote('Bluetooth is off.');
    final all = bluetooth.devices;
    final mine = all.where((d) => d.paired), near = all.where((d) => !d.paired);
    List<Widget> rows(Iterable<BluetoothDevice> list) => [
          for (final d in list) ...[
            PanelRow(
              glyph: glyphOf(d),
              on: d.connected,
              title: d.name,
              subtitle: _busyWith == d.path ? (d.connected ? 'Disconnecting…' : 'Connecting…') : [if (d.connected) 'Connected', if (d.battery != null) '${(d.battery! * 100).round()}%'].join(' · ').nullIfEmpty,
              onTap: _busyWith != null ? null : () => toggleDevice(d),
              trailing: !d.paired
                  ? null
                  : PanelButton('…', onTap: () {
                      _details = _details == d.path ? null : d.path;
                      changed();
                    }),
            ),
            if (_details == d.path)
              Padding(
                padding: const EdgeInsets.fromLTRB(44, 0, 9, 8),
                child: Row(children: [
                  PanelButton('Forget This Device', onTap: () => run(() => bluetooth.forget(d))),
                ]),
              ),
          ],
        ];
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (mine.isNotEmpty) const PanelSection('My Devices'),
      ...rows(mine),
      const PanelSection('Nearby Devices'),
      ...rows(near),
      if (near.isEmpty) PanelNote(bluetooth.discovering ? 'Looking for devices…' : 'None found.'),
    ]);
  }
}

extension on String {
  String? get nullIfEmpty => isEmpty ? null : this;
}

/// Does the code match? What is the PIN? Type this on the keyboard.
class PairingView extends StatefulWidget {
  const PairingView({super.key, required this.question});

  final PairingQuestion question;

  @override
  State<PairingView> createState() => _PairingViewState();
}

class _PairingViewState extends State<PairingView> {
  final _pin = TextEditingController();

  @override
  void dispose() {
    _pin.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = PanelColors.of(context);
    final q = widget.question;
    return Padding(
      padding: const EdgeInsets.fromLTRB(9, 4, 9, 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(
          switch (q.kind) {
            PairingKind.confirm => 'Does “${q.device}” show this code?',
            PairingKind.enterPin => 'Enter the code of “${q.device}”.',
            PairingKind.showCode => 'Type this code on “${q.device}”, then press Return.',
            PairingKind.allow => 'Let “${q.device}” connect to this computer?',
          },
          style: c.style(),
        ),
        const SizedBox(height: 10),
        if (q.code != null) Center(child: Text(q.code!, style: c.style(size: 26, weight: FontWeight.w600))),
        if (q.kind == PairingKind.enterPin) KlaraField(controller: _pin, autofocus: true, onSubmitted: q.answer),
        const SizedBox(height: 10),
        Row(mainAxisAlignment: MainAxisAlignment.end, children: [
          PanelButton(q.kind == PairingKind.showCode ? 'Close' : 'Cancel', onTap: () => q.answer(null)),
          if (q.kind != PairingKind.showCode) ...[
            const SizedBox(width: 6),
            PanelButton(
              q.kind == PairingKind.allow ? 'Allow' : 'Pair',
              primary: true,
              onTap: () => q.answer(q.kind == PairingKind.enterPin ? _pin.text : 'yes'),
            ),
          ],
        ]),
      ]),
    );
  }
}
