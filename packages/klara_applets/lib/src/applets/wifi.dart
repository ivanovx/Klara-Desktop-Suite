import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:klara_ui/klara_ui.dart';

import '../applet.dart';
import '../glyphs.dart';
import '../panel.dart';
import '../services/network.dart';

class WifiApplet extends AppletBase {
  WifiApplet(this.network) : super([network]);

  final NetworkService network;
  Timer? _scan;

  /// The network being asked a password for, or shown in detail.
  String? _asking, _details;
  bool _other = false;

  @override
  String get id => 'wifi';
  @override
  String get name => 'Wi-Fi';
  @override
  bool get available => network.hasWifi;
  @override
  String? get unavailableReason => network.running ? 'This computer has no Wi-Fi.' : 'NetworkManager is not running.';
  @override
  bool get active => network.enabled;
  @override
  String? get settingsPage => 'wifi';
  @override
  bool get hasTile => true;
  @override
  (bool, ValueChanged<bool>)? get mainSwitch => (network.enabled, setEnabled);

  void setEnabled(bool on) => run(() => network.hardwareOn || !on ? network.setEnabled(on) : throw const AppletException('Wi-Fi is switched off by a switch on the computer.'));

  AppletGlyph get glyph => network.enabled ? AppletGlyph.wifi : AppletGlyph.wifiOff;
  double get _level => network.current?.strength ?? 0.01;

  String get status {
    if (!network.enabled) return 'Off';
    final c = network.current;
    if (c == null) return network.wired ? 'Cable connected' : 'Not connected';
    return c.connecting ? 'Joining ${c.ssid}…' : c.ssid;
  }

  @override
  void onOpened() {
    super.onOpened();
    network.scan();
    _scan = Timer.periodic(const Duration(seconds: 10), (_) => network.scan());
  }

  @override
  void onClosed() {
    super.onClosed();
    _scan?.cancel();
    _asking = _details = null;
    _other = false;
  }

  Future<void> join(WifiNetwork n, [String? password]) async {
    _details = null;
    if (password == null && !n.known && (n.security == WifiSecurity.personal || n.security == WifiSecurity.wep)) {
      _asking = n.ssid;
      return changed();
    }
    if (password != null) _asking = null;
    await run(() async {
      try {
        await network.connect(n, password: password);
      } on PasswordNeeded {
        _asking = n.ssid;
        rethrow;
      }
    });
  }

  @override
  Widget buildIcon(BuildContext context, AppletStyle style) => GlyphIcon(glyph, color: style.color, level: _level);

  @override
  Widget buildTile(BuildContext context, VoidCallback open) =>
      PanelTile(glyph: glyph, on: network.enabled, level: _level, title: name, subtitle: status, onToggle: () => setEnabled(!network.enabled), onOpen: open);

  @override
  Widget buildContent(BuildContext context, VoidCallback close) {
    final c = PanelColors.of(context);
    final all = network.networks;
    List<Widget> rows(Iterable<WifiNetwork> list) => [
          for (final n in list) ...[
            PanelRow(
              glyph: AppletGlyph.wifi,
              level: n.strength,
              on: n.connected,
              title: n.ssid,
              subtitle: n.connecting ? 'Joining…' : null,
              trailing: n.security == WifiSecurity.open ? null : GlyphIcon(AppletGlyph.lock, color: c.muted, size: 11),
              onTap: () {
                if (!n.connected) {
                  join(n);
                } else {
                  _details = _details == n.ssid ? null : n.ssid;
                  changed();
                }
              },
            ),
            if (_asking == n.ssid)
              NetworkForm(
                key: ValueKey('ask ${n.ssid}'),
                onCancel: () {
                  _asking = null;
                  changed();
                },
                onJoin: (_, password) => join(n, password),
              ),
            if (_details == n.ssid && n.connected)
              Padding(
                padding: const EdgeInsets.fromLTRB(44, 0, 9, 8),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text([if (network.ipAddress != null) network.ipAddress!, n.band, '${(n.strength * 100).round()}%'].join(' · '), style: c.style(size: 11, color: c.muted)),
                  const SizedBox(height: 6),
                  Row(children: [
                    PanelButton('Disconnect', onTap: () => run(network.disconnect)),
                    const SizedBox(width: 6),
                    PanelButton('Forget', onTap: () => run(() => network.forget(n.ssid))),
                  ]),
                ]),
              ),
          ],
        ];
    if (!network.enabled) return const PanelNote('Wi-Fi is off.');
    final mine = all.where((n) => n.known || n.connected || n.connecting), others = all.where((n) => !(n.known || n.connected || n.connecting));
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (network.wired) const PanelRow(glyph: AppletGlyph.ethernet, on: true, title: 'Cable', subtitle: 'Connected'),
      if (network.connectivity == 2) const PanelNote('This network wants you to sign in. Open a web browser to do so.'),
      if (network.connectivity == 3) const PanelNote('Connected, but without internet.'),
      if (mine.isNotEmpty) const PanelSection('Known Networks'),
      ...rows(mine),
      if (others.isNotEmpty) const PanelSection('Other Networks'),
      ...rows(others),
      if (all.isEmpty) const PanelNote('Looking for networks…'),
      PanelRow(
          title: 'Other…',
          onTap: () {
            _other = !_other;
            changed();
          }),
      if (_other)
        NetworkForm(
          askName: true,
          onCancel: () {
            _other = false;
            changed();
          },
          onJoin: (ssid, password) async {
            if (await run(() => network.connectHidden(ssid, password: password))) _other = false;
            changed();
          },
        ),
    ]);
  }

  @override
  void dispose() {
    _scan?.cancel();
    super.dispose();
  }
}

/// Password, and the name too for a hidden network.
class NetworkForm extends StatefulWidget {
  const NetworkForm({super.key, this.askName = false, required this.onJoin, required this.onCancel});

  final bool askName;
  final void Function(String ssid, String password) onJoin;
  final VoidCallback onCancel;

  @override
  State<NetworkForm> createState() => _NetworkFormState();
}

class _NetworkFormState extends State<NetworkForm> {
  final _ssid = TextEditingController(), _password = TextEditingController();
  bool _show = false;

  bool get _ready {
    final n = _password.text.length;
    return widget.askName ? _ssid.text.isNotEmpty && (n == 0 || n >= 8) : n >= 5; // WEP keys are short
  }

  void _join() {
    if (_ready) widget.onJoin(_ssid.text, _password.text);
  }

  @override
  void dispose() {
    _ssid.dispose();
    _password.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = PanelColors.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(9, 2, 9, 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (widget.askName) ...[
          KlaraField(controller: _ssid, placeholder: 'Network name', autofocus: true, onChanged: (_) => setState(() {})),
          const SizedBox(height: 6),
        ],
        KlaraField(controller: _password, placeholder: widget.askName ? 'Password, if it has one' : 'Password', obscure: !_show, autofocus: !widget.askName, onChanged: (_) => setState(() {}), onSubmitted: (_) => _join()),
        const SizedBox(height: 7),
        Row(children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => setState(() => _show = !_show),
            child: Text(_show ? 'Hide password' : 'Show password', style: c.style(size: 11.5, color: KlaraTokens.accent)),
          ),
          const Spacer(),
          PanelButton('Cancel', onTap: widget.onCancel),
          const SizedBox(width: 6),
          PanelButton('Join', primary: true, onTap: _ready ? _join : null),
        ]),
      ]),
    );
  }
}
