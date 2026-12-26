import 'dart:async';

import 'package:dbus/dbus.dart';
import 'package:flutter/foundation.dart';

import 'bus_object.dart';

/// A program that plays something (`org.mpris.MediaPlayer2.*`).
class MediaPlayer {
  MediaPlayer._(this._client, this.busName);

  static const _root = 'org.mpris.MediaPlayer2', _player = 'org.mpris.MediaPlayer2.Player';
  static final _path = DBusObjectPath('/org/mpris/MediaPlayer2');

  final DBusClient _client;
  final String busName;
  final Map<String, DBusValue> _props = {};
  StreamSubscription<DBusSignal>? _signals;
  int _changed = 0;

  Map<String, DBusValue> get _meta => switch (_props['Metadata']) { final DBusDict d when d.signature.value == 'a{sv}' => d.asStringVariantDict(), _ => const {} };

  String get name => _props['Identity'].string ?? busName.substring(_root.length + 1);
  String get title => _meta['xesam:title'].string ?? '';
  String get artist => switch (_meta['xesam:artist']) { final DBusArray a when a.childSignature.value == 's' => a.asStringArray().join(', '), final v => v.string ?? '' };
  String get album => _meta['xesam:album'].string ?? '';

  /// A cover on this computer. Those on the net are not fetched: that would
  /// tell others what is playing.
  String? get cover {
    final u = _meta['mpris:artUrl'].string ?? '';
    if (!u.startsWith('file:///')) return null;
    try {
      return Uri.parse(u).toFilePath();
    } catch (_) {
      return null;
    }
  }

  bool get playing => _props['PlaybackStatus'].string == 'Playing';
  bool get stopped => _props['PlaybackStatus'].string == 'Stopped';
  bool get canNext => _props['CanGoNext'].boolean ?? false;
  bool get canPrevious => _props['CanGoPrevious'].boolean ?? false;
  bool get canPlay => playing ? _props['CanPause'].boolean ?? true : _props['CanPlay'].boolean ?? true;
  bool get canRaise => _props['CanRaise'].boolean ?? false;

  Future<void> playPause() => _call(_player, 'PlayPause');
  Future<void> next() => _call(_player, 'Next');
  Future<void> previous() => _call(_player, 'Previous');
  Future<void> stop() => _call(_player, 'Stop');
  Future<void> raise() => _call(_root, 'Raise');

  Future<void> _call(String interface, String method) =>
      _client.callMethod(destination: busName, path: _path, interface: interface, name: method).timeout(const Duration(seconds: 5));
}

/// Follows all players on the bus.
class MediaService extends ChangeNotifier {
  MediaService();

  DBusClient? _client;
  final Map<String, MediaPlayer> _players = {};
  int _clock = 0;
  bool _disposed = false;

  /// The one that matters first: playing before paused, then the last used.
  List<MediaPlayer> get players => _players.values.where((p) => p._props.isNotEmpty && !(p.stopped && p.title.isEmpty)).toList()
    ..sort((a, b) => a.playing != b.playing ? (a.playing ? -1 : 1) : b._changed - a._changed);
  MediaPlayer? get current => players.firstOrNull;

  Future<void> start(DBusClient client) async {
    _client = client;
    for (final n in await client.listNames()) {
      ownerChanged(n, true);
    }
  }

  void ownerChanged(String name, bool present) {
    final client = _client;
    if (client == null || _disposed || !name.startsWith('${MediaPlayer._root}.')) return;
    _drop(name);
    if (present) _follow(_players[name] = MediaPlayer._(client, name));
    notifyListeners();
  }

  void _drop(String name) => _players.remove(name)?._signals?.cancel().catchError((Object _) {});

  Future<void> _follow(MediaPlayer p) async {
    final o = DBusRemoteObject(p._client, name: p.busName, path: MediaPlayer._path);
    p._signals = o.propertiesChanged.listen((s) {
      if (s.propertiesInterface != MediaPlayer._player && s.propertiesInterface != MediaPlayer._root) return;
      p._props.addAll(s.changedProperties);
      if (s.changedProperties.containsKey('PlaybackStatus')) p._changed = ++_clock;
      if (s.invalidatedProperties.isNotEmpty) _read(p, o);
      if (!_disposed) notifyListeners();
    }, onError: (Object _) {});
    // Some take their name first and their place on it a moment later.
    if (!await _read(p, o)) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
      await _read(p, o);
    }
  }

  Future<bool> _read(MediaPlayer p, DBusRemoteObject o) async {
    try {
      const patience = Duration(seconds: 5);
      final root = await o.getAllProperties(MediaPlayer._root).timeout(patience);
      final player = await o.getAllProperties(MediaPlayer._player).timeout(patience);
      // Together: with one of them it would show without a title.
      p._props
        ..addAll(root)
        ..addAll(player);
      if (!_disposed && _players[p.busName] == p) notifyListeners();
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _players.keys.toList().forEach(_drop);
    super.dispose();
  }
}
