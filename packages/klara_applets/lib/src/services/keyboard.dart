import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:xml/xml.dart';

/// One way to type: an xkb layout, perhaps a variant of it.
@immutable
class InputSource {
  const InputSource(this.layout, {this.variant = '', this.name = ''});

  final String layout;
  final String variant;

  /// "Bulgarian (new phonetic)"
  final String name;

  String get label => name.isNotEmpty ? name : badge;

  /// Short sign for the Pane.
  String get badge => layout.toUpperCase();

  Map<String, Object?> toJson() => {'layout': layout, 'variant': variant, 'name': name};

  static InputSource? fromJson(Object? j) {
    if (j is! Map || !_safe(j['layout']) || (j['layout'] as String).isEmpty || !_safe(j['variant'] ?? '')) return null;
    return InputSource(j['layout'] as String, variant: j['variant'] as String? ?? '', name: j['name'] as String? ?? '');
  }

  /// A comma would make two layouts of one.
  static bool _safe(Object? s) => s is String && RegExp(r'^[\w+-]*$').hasMatch(s);

  @override
  bool operator ==(Object o) => o is InputSource && o.layout == layout && o.variant == variant;
  @override
  int get hashCode => Object.hash(layout, variant);
}

/// Keys that switch to the next source.
enum SwitchKey {
  superSpace('⌘ Space', 'grp:win_space_toggle'),
  ctrlSpace('⌃ Space', 'grp:ctrl_space_toggle'),
  altShift('⌥ ⇧', 'grp:alt_shift_toggle'),
  ctrlShift('⌃ ⇧', 'grp:ctrl_shift_toggle'),
  capsLock('Caps Lock', 'grp:caps_toggle'),
  none('None', '');

  const SwitchKey(this.label, this.option);
  final String label;
  final String option;
}

enum CapsKey {
  caps('Caps Lock', ''),
  ctrl('Control', 'ctrl:nocaps'),
  escape('Escape', 'caps:escape'),
  none('No Action', 'caps:none');

  const CapsKey(this.label, this.option);
  final String label;
  final String option;
}

/// Input sources and how the keys behave. The compositor does the work (for
/// itself, its own apps and every client); this decides and remembers.
class KeyboardService extends ChangeNotifier {
  KeyboardService({required this.configure, required this.select, File? file, this.xkbRules = '/usr/share/X11/xkb/rules/evdev.xml', File? systemDefault}) : _file = file ?? _defaultFile() {
    if (!_load()) _sources = _systemSources(systemDefault ?? File('/etc/default/keyboard'));
    apply();
  }

  /// Four is what the keyboard protocol can carry.
  static const maxSources = 4;

  /// Sends the layouts to the compositor: false if it does not know one.
  final Future<bool> Function({required String layouts, required String variants, required String options, required int rate, required int delay}) configure;
  final Future<void> Function(int group) select;
  final File _file;
  final String xkbRules;

  static File _defaultFile() {
    final env = Platform.environment;
    final config = env['XDG_CONFIG_HOME'] ?? '';
    return File('${config.isNotEmpty ? config : '${env['HOME']}/.config'}/klara/keyboard.json');
  }

  List<InputSource> _sources = const [InputSource('us', name: 'English (US)')];
  int _active = 0;
  SwitchKey _switchKey = SwitchKey.superSpace;
  CapsKey _capsKey = CapsKey.caps;
  bool _swapAltSuper = false;
  bool _perWindow = false;
  int _rate = 25, _delay = 500;

  List<InputSource> get sources => _sources;
  int get activeIndex => _active;
  InputSource get active => _sources[_active];
  SwitchKey get switchKey => _switchKey;
  CapsKey get capsKey => _capsKey;
  bool get swapAltSuper => _swapAltSuper;
  bool get perWindow => _perWindow;

  /// Repeats per second (0 = off) and milliseconds before the first.
  int get rate => _rate;
  int get delay => _delay;

  /// The sign of source [i]; a second Bulgarian is "BG2".
  String badge(int i) {
    final same = [for (var k = 0; k < _sources.length; k++) if (_sources[k].layout == _sources[i].layout) k];
    final n = same.indexOf(i);
    return n == 0 ? _sources[i].badge : '${_sources[i].badge}${n + 1}';
  }

  // ── changes ──────────────────────────────────────────────────────────────

  Future<void> apply() async {
    final ok = await configure(
      layouts: _sources.map((s) => s.layout).join(','),
      variants: _sources.map((s) => s.variant).join(','),
      options: [_switchKey.option, _capsKey.option, if (_swapAltSuper) 'altwin:swap_alt_win'].where((s) => s.isNotEmpty).join(','),
      rate: _rate,
      delay: _delay,
    );
    if (ok && _active != 0) await select(_active);
  }

  void _set(VoidCallback change) {
    final was = active;
    change();
    _active = _sources.indexOf(was).clamp(0, _sources.length - 1);
    _save();
    notifyListeners();
    apply();
  }

  void addSource(InputSource s) {
    if (_sources.length >= maxSources || _sources.contains(s)) return;
    _set(() => _sources = [..._sources, s]);
  }

  void removeSource(InputSource s) {
    if (_sources.length < 2) return; // something must type
    _set(() => _sources = [for (final x in _sources) if (x != s) x]);
  }

  void moveSource(InputSource s, int by) {
    final i = _sources.indexOf(s), to = i + by;
    if (i < 0 || to < 0 || to >= _sources.length) return;
    _set(() => _sources = [..._sources]..removeAt(i)..insert(to, s));
  }

  void configureKeys({SwitchKey? switchKey, CapsKey? capsKey, bool? swapAltSuper, bool? perWindow, int? rate, int? delay}) => _set(() {
        _switchKey = switchKey ?? _switchKey;
        _capsKey = capsKey ?? _capsKey;
        _swapAltSuper = swapAltSuper ?? _swapAltSuper;
        _perWindow = perWindow ?? _perWindow;
        _rate = rate ?? _rate;
        _delay = delay ?? _delay;
        if (!_perWindow) _ofWindow.clear();
      });

  void use(int i) {
    if (i < 0 || i >= _sources.length || i == _active) return;
    groupChanged(i);
    select(i);
  }

  void next() => use((_active + 1) % _sources.length);

  /// The compositor switched (a key did).
  void groupChanged(int group) {
    if (group < 0 || group >= _sources.length || group == _active) return;
    _active = group;
    if (_window != null) _ofWindow[_window!] = group;
    _save();
    notifyListeners();
  }

  // ── per window ───────────────────────────────────────────────────────────

  final Map<int, int> _ofWindow = {};
  int? _window;

  /// Another window has the keyboard. A new one starts with what is in use.
  void windowFocused(int? id) {
    if (!_perWindow || id == null || id == _window) return;
    _window = id;
    final g = _ofWindow[id];
    g == null ? _ofWindow[id] = _active : use(g);
  }

  // ── files ────────────────────────────────────────────────────────────────

  bool _load() {
    try {
      final m = jsonDecode(_file.readAsStringSync()) as Map;
      final s = [for (final x in m['sources'] as List) InputSource.fromJson(x)].nonNulls.toList();
      if (s.isEmpty) return false;
      _sources = s.take(maxSources).toList();
      _active = ((m['active'] as num?)?.toInt() ?? 0).clamp(0, _sources.length - 1);
      _switchKey = SwitchKey.values.asNameMap()[m['switch_key']] ?? _switchKey;
      _capsKey = CapsKey.values.asNameMap()[m['caps_key']] ?? _capsKey;
      _swapAltSuper = m['swap_alt_super'] == true;
      _perWindow = m['per_window'] == true;
      _rate = ((m['rate'] as num?)?.toInt() ?? _rate).clamp(0, 100);
      _delay = ((m['delay'] as num?)?.toInt() ?? _delay).clamp(100, 5000);
      return true;
    } catch (_) {
      return false;
    }
  }

  void _save() {
    try {
      _file.parent.createSync(recursive: true);
      _file.writeAsStringSync(jsonEncode({
        'sources': [for (final s in _sources) s.toJson()],
        'active': _active,
        'switch_key': _switchKey.name,
        'caps_key': _capsKey.name,
        'swap_alt_super': _swapAltSuper,
        'per_window': _perWindow,
        'rate': _rate,
        'delay': _delay,
      }));
    } on FileSystemException catch (e) {
      debugPrint('[Keyboard] ${e.message}');
    }
  }

  /// What the computer was installed with (Debian's file).
  static List<InputSource> _systemSources(File f) {
    var layouts = const ['us'], variants = const <String>[];
    try {
      for (final line in f.readAsLinesSync()) {
        final m = RegExp(r'^\s*XKB(LAYOUT|VARIANT)="?([\w,+-]*)"?').firstMatch(line);
        if (m == null || m[2]!.isEmpty) continue;
        m[1] == 'LAYOUT' ? layouts = m[2]!.split(',') : variants = m[2]!.split(',');
      }
    } on FileSystemException {
      // Another distribution: English until something is chosen.
    }
    return [
      for (final (i, l) in layouts.indexed.take(maxSources))
        InputSource(l, variant: i < variants.length ? variants[i] : '', name: l == 'us' && (i >= variants.length || variants[i].isEmpty) ? 'English (US)' : ''),
    ];
  }

  Future<List<InputSource>>? _catalog;

  /// Every layout this computer knows, by name.
  Future<List<InputSource>> catalog() => _catalog ??= () async {
        final all = await compute(_parseAt, xkbRules);
        // Sources from the system's file came without a name.
        var named = false;
        final s = [
          for (final x in _sources)
            if (x.name.isEmpty) all.where((y) => y == x).firstOrNull ?? x else x,
        ];
        for (final (i, x) in s.indexed) {
          named |= x.name != _sources[i].name;
        }
        if (named) {
          _sources = s;
          notifyListeners();
        }
        return all;
      }();

  static List<InputSource> _parseAt(String path) => parseCatalog(File(path));

  static List<InputSource> parseCatalog(File f) {
    final String text;
    try {
      text = f.readAsStringSync();
    } on FileSystemException {
      return const [InputSource('us', name: 'English (US)')];
    }
    final list = <InputSource>[];
    String of(XmlElement e, String tag) => e.getElement('configItem')?.getElement(tag)?.innerText ?? '';
    for (final l in XmlDocument.parse(text).rootElement.getElement('layoutList')!.findElements('layout')) {
      final id = of(l, 'name');
      if (id == 'custom') continue;
      list.add(InputSource(id, name: of(l, 'description')));
      for (final v in l.getElement('variantList')?.findElements('variant') ?? const <XmlElement>[]) {
        list.add(InputSource(id, variant: of(v, 'name'), name: of(v, 'description')));
      }
    }
    return list..sort((a, b) => a.name.compareTo(b.name));
  }
}
