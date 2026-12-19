import 'package:flutter/widgets.dart';
import 'package:klara_ui/klara_ui.dart';

import 'applet.dart';
import 'applets/clock.dart';
import 'panel.dart';
import 'services/keyboard.dart';
import 'standard.dart';

/// The applets' part of System Settings.
class AppletSettings extends StatelessWidget {
  const AppletSettings({super.key, required this.page, required this.applets, required this.openSheet, required this.closeSheet});

  final String page;
  final KlaraApplets applets;

  /// Shows a sheet over the settings window.
  final ValueChanged<Widget> openSheet;
  final VoidCallback closeSheet;

  /// Page id → name in the side bar. Applets' `settingsPage` is one of these.
  static const pages = {
    'wifi': 'Wi-Fi',
    'bluetooth': 'Bluetooth',
    'sound': 'Sound',
    'keyboard': 'Keyboard',
    'datetime': 'Date & Time',
    'menubar': 'Menu Bar',
  };

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([applets.host, applets.keyboard]),
        builder: (context, _) => switch (page) {
          'wifi' => _AppletPage(key: const ValueKey('wifi'), applet: applets.wifi),
          'bluetooth' => _AppletPage(key: const ValueKey('bluetooth'), applet: applets.bluetooth),
          'sound' => _AppletPage(key: const ValueKey('sound'), applet: applets.sound),
          'keyboard' => _keyboard(),
          'datetime' => _DateTimePage(clock: applets.clock, openSheet: openSheet, closeSheet: closeSheet),
          _ => _menuBar(),
        },
      );

  Widget _keyboard() {
    final k = applets.keyboard;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SettingsTitle('Keyboard'),
      SettingsGroup(children: [
        for (final (i, s) in k.sources.indexed)
          Row(children: [
            SizedBox(width: 38, child: Text(k.badge(i), style: uiText(size: 12, weight: FontWeight.w700, color: const Color(0x8C000000)))),
            Expanded(child: Text(s.label, style: uiText())),
            KlaraIconButton('↑', onTap: i == 0 ? null : () => k.moveSource(s, -1)),
            KlaraIconButton('↓', onTap: i == k.sources.length - 1 ? null : () => k.moveSource(s, 1)),
            KlaraIconButton('−', onTap: k.sources.length < 2 ? null : () => k.removeSource(s)),
          ]),
        SettingsRow(
          'Input sources',
          KlaraButton(
            'Add…',
            onTap: k.sources.length >= KeyboardService.maxSources
                ? null
                : () => openSheet(KlaraPicker<InputSource>(
                      title: 'Add an input source',
                      button: 'Add',
                      items: k.catalog(),
                      label: (s) => s.name,
                      onCancel: closeSheet,
                      onPick: (s) {
                        k.addSource(s);
                        closeSheet();
                      },
                    )),
          ),
          hint: 'Up to ${KeyboardService.maxSources}.',
        ),
      ]),
      SettingsGroup(children: [
        SettingsRow('Switch with', KlaraChoice(value: k.switchKey, choices: {for (final x in SwitchKey.values) x: x.label}, onChanged: (v) => k.configureKeys(switchKey: v))),
        SettingsRow('Remember the source of each window', KlaraSwitch(value: k.perWindow, onChanged: (v) => k.configureKeys(perWindow: v))),
      ]),
      SettingsGroup(children: [
        SettingsRow(
          'Key repeat',
          KlaraChoice(value: _near(const [0, 10, 18, 25, 33, 45], k.rate), choices: const {0: 'Off', 10: 'Slow', 18: 'Medium', 25: 'Normal', 33: 'Fast', 45: 'Very Fast'}, onChanged: (v) => k.configureKeys(rate: v)),
        ),
        SettingsRow(
          'Delay until repeat',
          KlaraChoice(value: _near(const [200, 300, 500, 750, 1000], k.delay), choices: const {200: 'Very Short', 300: 'Short', 500: 'Normal', 750: 'Long', 1000: 'Very Long'}, onChanged: (v) => k.configureKeys(delay: v)),
        ),
        SettingsRow('Caps Lock key', KlaraChoice(value: k.capsKey, choices: {for (final x in CapsKey.values) x: x.label}, onChanged: (v) => k.configureKeys(capsKey: v))),
        SettingsRow('Swap Alt and Super', KlaraSwitch(value: k.swapAltSuper, onChanged: (v) => k.configureKeys(swapAltSuper: v)), hint: 'Puts ⌘ next to the space bar on a PC keyboard.'),
      ]),
    ]);
  }

  static int _near(List<int> l, int v) => l.reduce((a, b) => (a - v).abs() <= (b - v).abs() ? a : b);

  Widget _menuBar() {
    final h = applets.host, a = applets.appearance;
    final list = h.applets;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SettingsTitle('Menu Bar'),
      SettingsGroup(children: [
        for (final (i, x) in list.indexed)
          Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(x.name, style: uiText()),
                if (!x.available) Text(x.unavailableReason ?? 'Not available.', style: uiText(size: 11, color: const Color(0x8C000000))),
                if (x.hasTile && x.available) KlaraCheck(value: x.inControlCenter, label: 'In Control Centre', onChanged: (v) => x.inControlCenter = v),
              ]),
            ),
            KlaraIconButton('↑', onTap: i == 0 ? null : () => h.move(x.id, before: list[i - 1].id)),
            KlaraIconButton('↓', onTap: i == list.length - 1 ? null : () => h.move(x.id, before: i + 2 < list.length ? list[i + 2].id : null)),
            const SizedBox(width: 6),
            KlaraChoice(value: x.show, choices: {for (final s in AppletShow.values) s: s.label}, onChanged: (v) => x.show = v),
          ]),
      ]),
      const SettingsNote('From top to bottom here is left to right in the menu bar. There, hold ⌘ and drag an item to move it, or drag it out to hide it.'),
      const SettingsTitle('Appearance'),
      SettingsGroup(children: [
        SettingsRow('Dark glass', KlaraSwitch(value: a.dark, onChanged: (v) => a.dark = v)),
        SettingsRow('Reduce transparency', KlaraSwitch(value: a.reduceTransparency, onChanged: (v) => a.reduceTransparency = v)),
        SettingsRow('Battery percentage', KlaraSwitch(value: applets.battery.showPercent, onChanged: applets.battery.available ? (v) => applets.battery.showPercent = v : null)),
      ]),
    ]);
  }
}

/// A round small button with a sign.
class KlaraIconButton extends StatelessWidget {
  const KlaraIconButton(this.sign, {super.key, required this.onTap});
  final String sign;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: SizedBox(width: 24, height: 24, child: Center(child: Text.rich(symbolText(sign), style: uiText(size: 14, color: Color(onTap == null ? 0x33000000 : 0xB3000000))))),
      );
}

/// What an applet shows in its panel, as a page: it is "open" while on show,
/// so it scans, asks and reports just the same.
class _AppletPage extends StatefulWidget {
  const _AppletPage({super.key, required this.applet});
  final AppletBase applet;
  @override
  State<_AppletPage> createState() => _AppletPageState();
}

class _AppletPageState extends State<_AppletPage> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.applet.onOpened();
    });
  }

  @override
  void dispose() {
    widget.applet.onClosed();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final a = widget.applet;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SettingsTitle(a.name),
      if (!a.available)
        SettingsNote(a.unavailableReason ?? 'Not available.')
      else
        // The page is light whatever the glass is.
        GlassSettings(
          data: const GlassSettingsData(),
          child: SettingsGroup(children: [
            ListenableBuilder(
              listenable: a,
              builder: (context, _) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                if (a.settingsSwitch case (final on, final set)) SettingsRow(a.name, KlaraSwitch(value: on, onChanged: set)),
                if (a.error != null) Padding(padding: const EdgeInsets.all(9), child: Text(a.error!, style: uiText(size: 12, color: PanelColors.of(context).error))),
                a.settingsContent(context),
              ]),
            ),
          ]),
        ),
    ]);
  }
}

class _DateTimePage extends StatelessWidget {
  const _DateTimePage({required this.clock, required this.openSheet, required this.closeSheet});

  final ClockApplet clock;
  final ValueChanged<Widget> openSheet;
  final VoidCallback closeSheet;

  @override
  Widget build(BuildContext context) {
    final t = clock.time, c = clock;
    Widget flag(String label, bool value, ValueChanged<bool>? set, {String? hint}) => SettingsRow(label, KlaraSwitch(value: value, onChanged: set), hint: hint);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SettingsTitle('Date & Time'),
      SettingsGroup(children: [
        SettingsRow(c.barText(t.now), const SizedBox.shrink(), hint: 'As it looks in the menu bar.'),
        flag('24-hour time', c.use24h, (v) => c.use24h = v),
        if (!c.use24h) flag('Show AM/PM', c.showAmPm, (v) => c.showAmPm = v),
        flag('Show seconds', c.showSeconds, (v) => c.showSeconds = v),
        flag('Show the date', c.showDate, (v) => c.showDate = v),
        flag('Show the day of the week', c.showWeekday, (v) => c.showWeekday = v),
      ]),
      SettingsGroup(children: [
        SettingsRow(
          'Language of dates',
          KlaraButton('${ClockApplet.languages[c.language] ?? c.language}  ▾', onTap: () {
            openSheet(KlaraPicker<String>(
              title: 'Language of dates',
              items: Future.value(ClockApplet.languages.keys.toList()),
              label: (l) => ClockApplet.languages[l]!,
              onCancel: closeSheet,
              onPick: (l) {
                c.language = l;
                closeSheet();
              },
            ));
          }),
        ),
        SettingsRow('First day of the week', KlaraChoice(value: c.firstDayChoice, choices: const {0: 'Automatic', 1: 'Monday', 6: 'Saturday', 7: 'Sunday'}, onChanged: (v) => c.firstDayChoice = v)),
        flag('Week numbers in the calendar', c.weekNumbers, (v) => c.weekNumbers = v),
      ]),
      if (c.error != null) SettingsNote(c.error!),
      if (!t.canSet)
        const SettingsNote('The system clock can be set here once the systemd time service is running.')
      else
        SettingsGroup(children: [
          flag('Set time automatically', t.automatic, t.canAutomatic || t.automatic ? (v) => c.run(() => t.setAutomatic(v)) : null, hint: t.canAutomatic ? null : 'No time synchronisation is installed.'),
          SettingsRow(
            'Time zone',
            KlaraButton('${t.zone.replaceAll('_', ' ')}  ▾', onTap: () {
              openSheet(KlaraPicker<String>(
                title: 'Time zone',
                items: t.zones(),
                label: (z) => z.replaceAll('_', ' '),
                onCancel: closeSheet,
                onPick: (z) {
                  closeSheet();
                  c.run(() => t.setZone(z));
                },
              ));
            }),
          ),
          if (!t.automatic)
            SettingsRow(
              'Date and time',
              KlaraButton('Set…', onTap: () => openSheet(_SetTimeSheet(now: t.now, onCancel: closeSheet, onSet: (v) {
                    closeSheet();
                    c.run(() => t.setTime(v));
                  }))),
            ),
        ]),
    ]);
  }
}

class _SetTimeSheet extends StatefulWidget {
  const _SetTimeSheet({required this.now, required this.onSet, required this.onCancel});
  final DateTime now;
  final ValueChanged<DateTime> onSet;
  final VoidCallback onCancel;
  @override
  State<_SetTimeSheet> createState() => _SetTimeSheetState();
}

class _SetTimeSheetState extends State<_SetTimeSheet> {
  late final _text = TextEditingController(text: widget.now.toString().substring(0, 16));

  /// DateTime.parse turns 31 February into March; that is a typing error here.
  DateTime? get _value {
    final s = _text.text.trim();
    if (!RegExp(r'^\d{4}-\d\d-\d\d \d\d:\d\d$').hasMatch(s)) return null;
    final t = DateTime.tryParse(s);
    return t != null && t.toString().startsWith(s) ? t : null;
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _set() {
    if (_value case final v?) widget.onSet(v);
  }

  @override
  Widget build(BuildContext context) => KlaraSheet(
        title: 'Set date and time',
        message: 'Year-month-day hours:minutes',
        hasFields: true,
        onCancel: widget.onCancel,
        onSubmit: _set,
        buttons: [KlaraButton('Cancel', onTap: widget.onCancel), KlaraButton('Set', primary: true, onTap: _value == null ? null : _set)],
        child: KlaraField(controller: _text, autofocus: true, onChanged: (_) => setState(() {}), onSubmitted: (_) => _set()),
      );
}
