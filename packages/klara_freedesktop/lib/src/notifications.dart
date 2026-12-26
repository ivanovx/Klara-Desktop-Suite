import 'dart:async';

import 'package:dbus/dbus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show StringCharacters;

import 'bus_object.dart';
import 'pixels.dart';

enum Urgency { low, normal, critical }

/// Why a notification is gone, as the protocol numbers it.
enum CloseReason {
  expired(1),
  dismissed(2),
  closed(3),
  other(4);

  const CloseReason(this.code);
  final int code;
}

/// Something a program told the user.
@immutable
class AppNotification {
  const AppNotification({
    required this.id,
    this.sender,
    this.appName = '',
    this.icon = '',
    this.image,
    this.imagePath,
    required this.summary,
    this.body = '',
    this.actions = const [],
    this.urgency = Urgency.normal,
    this.desktopEntry,
    this.transient = false,
    this.resident = false,
    this.progress,
    this.timeout,
    required this.time,
  });

  final int id;

  /// The bus connection that sent it.
  final String? sender;
  final String appName;

  /// Icon name or path of the program; may be empty.
  final String icon;

  /// What it is about: a face, a cover. As pixels, or an icon name or path.
  final Pixels? image;
  final String? imagePath;
  final String summary;

  /// May have the markup of the specification, see `notificationText`.
  final String body;

  /// Key and label of the buttons. The key `default` is a click on the
  /// notification itself.
  final List<(String, String)> actions;
  final Urgency urgency;
  final String? desktopEntry;

  /// Not kept once its banner is gone.
  final bool transient;

  /// Stays after one of its actions was used.
  final bool resident;

  /// 0..100
  final int? progress;

  /// How long the banner stays; null = as long as we like, zero = until the
  /// user acts.
  final Duration? timeout;
  final DateTime time;

  bool get hasDefault => actions.any((a) => a.$1 == 'default');
  Iterable<(String, String)> get buttons => actions.where((a) => a.$1 != 'default' && a.$2.isNotEmpty);
}

/// `org.freedesktop.Notifications`: takes them in, decides which show as
/// banners, and keeps them until the user has seen to them.
class NotificationService extends ChangeNotifier {
  NotificationService({this.bannerTime = const Duration(seconds: 5), this.activationToken});

  static const busName = 'org.freedesktop.Notifications';
  static const maxKept = 100, maxBanners = 3;

  final Duration bannerTime;

  /// Lets the program raise its window when an action is used.
  final Future<String?> Function()? activationToken;

  /// The user clicked a notification that has no action of its own.
  void Function(AppNotification n)? onOpen;

  final List<AppNotification> _all = [];
  final List<int> _banners = [];
  final Map<int, Timer> _timers = {};
  final Set<int> _held = {};
  int _last = 0;
  int _unread = 0;
  bool _quiet = false;

  /// Newest first.
  List<AppNotification> get all => List.unmodifiable(_all);

  /// The ones on the screen now, newest first.
  List<AppNotification> get banners => [for (final id in _banners.take(maxBanners)) _find(id)!];

  /// Came in since the list was last open.
  int get unread => _unread;

  void markRead() {
    if (_unread == 0) return;
    _unread = 0;
    notifyListeners();
  }

  /// "Do Not Disturb": only critical ones show a banner.
  bool get quiet => _quiet;
  set quiet(bool v) {
    if (v == _quiet) return;
    _quiet = v;
    if (v) {
      for (final id in [..._banners]) {
        if (_find(id)?.urgency != Urgency.critical) _endBanner(id);
      }
    }
    notifyListeners();
  }

  AppNotification? _find(int id) => _all.where((n) => n.id == id).firstOrNull;

  // ── coming in ────────────────────────────────────────────────────────────

  /// Shows what [make] returns for the id it gets. [replaces] is the id of
  /// one that this is a new version of, or 0.
  int post(AppNotification Function(int id) make, {int replaces = 0, String? sender}) {
    final old = replaces == 0 ? null : _find(replaces);
    // An id belongs to who got it: nobody rewrites another program's.
    final mine = old != null && old.sender == sender;
    final id = mine ? replaces : ++_last;
    final n = make(id);
    final at = mine ? _all.indexOf(old) : 0;
    if (mine) _all.removeAt(at);
    // A new version (progress) stays where it was.
    _all.insert(at, n);
    if (!mine) _unread++;
    while (_all.length > maxKept) {
      _remove(_all.last.id, CloseReason.other);
    }
    if (!_quiet || n.urgency == Urgency.critical) {
      if (!_banners.contains(id)) _banners.insert(0, id);
      _arm(n);
    } else if (n.transient) {
      _remove(id, CloseReason.expired);
    }
    notifyListeners();
    return id;
  }

  void _arm(AppNotification n) {
    _timers.remove(n.id)?.cancel();
    if (_held.contains(n.id)) return;
    final after = n.timeout ?? (n.urgency == Urgency.critical ? Duration.zero : bannerTime);
    if (after == Duration.zero) return;
    _timers[n.id] = Timer(after, () {
      _endBanner(n.id);
      notifyListeners();
    });
  }

  /// The pointer is on the banner: it does not leave under it.
  void hold(int id, bool on) {
    if (on ? !_held.add(id) : !_held.remove(id)) return;
    final n = _find(id);
    if (on) {
      _timers.remove(id)?.cancel();
    } else if (n != null && _banners.contains(id)) {
      _arm(n);
    }
  }

  void _endBanner(int id) {
    _timers.remove(id)?.cancel();
    _held.remove(id);
    _banners.remove(id);
    if (_find(id)?.transient ?? false) _remove(id, CloseReason.expired);
  }

  /// The list is open and shows them all.
  void endBanners() {
    [..._banners].forEach(_endBanner);
    notifyListeners();
  }

  // ── going ────────────────────────────────────────────────────────────────

  void _remove(int id, CloseReason why) {
    final n = _find(id);
    if (n == null) return;
    _all.remove(n);
    _timers.remove(id)?.cancel();
    _held.remove(id);
    _banners.remove(id);
    if (_unread > _all.length) _unread = _all.length;
    _object.emit('NotificationClosed', [DBusUint32(id), DBusUint32(why.code)], to: n.sender);
  }

  void close(int id, [CloseReason why = CloseReason.dismissed]) {
    _remove(id, why);
    notifyListeners();
  }

  void clear() {
    for (final n in [..._all]) {
      _remove(n.id, CloseReason.dismissed);
    }
    notifyListeners();
  }

  /// A button of [n], or with `default` a click on it.
  Future<void> invoke(AppNotification n, String key) async {
    if (key == 'default' && !n.hasDefault) {
      onOpen?.call(n);
    } else {
      final token = await activationToken?.call();
      if (token != null && token.isNotEmpty) await _object.emit('ActivationToken', [DBusUint32(n.id), DBusString(token)], to: n.sender);
      await _object.emit('ActionInvoked', [DBusUint32(n.id), DBusString(key)], to: n.sender);
    }
    if (n.resident) {
      _endBanner(n.id);
    } else {
      _remove(n.id, CloseReason.dismissed);
    }
    notifyListeners();
  }

  // ── D-Bus ────────────────────────────────────────────────────────────────

  late final BusObject _object = BusObject(
    '/org/freedesktop/Notifications',
    busName,
    methods: {
      'Notify': BusMethod('susssasa{sv}i', 'u', (c) => [DBusUint32(_onNotify(c))]),
      'CloseNotification': BusMethod('u', '', (c) {
        final n = _find(c.values[0].asUint32());
        if (n != null && n.sender == c.sender) close(n.id, CloseReason.closed);
        return const [];
      }),
      'GetCapabilities': BusMethod('', 'as', (_) => [DBusArray.string(const ['actions', 'body', 'body-markup', 'icon-static', 'persistence'])]),
      'GetServerInformation': BusMethod('', 'ssss', (_) => const [DBusString('Klara'), DBusString('Klara'), DBusString('0.1'), DBusString('1.2')]),
    },
    signals: const {'NotificationClosed': 'uu', 'ActionInvoked': 'us', 'ActivationToken': 'us'},
  );
  DBusObject get object => _object;

  int _onNotify(DBusMethodCall c) {
    final v = c.values;
    final hints = v[6].asStringVariantDict();
    final actions = v[5].asStringArray().toList();
    final path = _iconPath((hints['image-path'] ?? hints['image_path']).string ?? '');
    final progress = hints['value'].integer;
    final ms = v[7].asInt32();
    final entry = hints['desktop-entry'].string;
    return post(
      replaces: v[1].asUint32(),
      sender: c.sender,
      (id) => AppNotification(
        id: id,
        sender: c.sender,
        appName: _short(v[0].asString(), 80),
        icon: _iconPath(v[2].asString()),
        image: Pixels.fromHint(hints['image-data'] ?? hints['image_data'] ?? hints['icon_data']),
        imagePath: path.isEmpty ? null : path,
        summary: _short(v[3].asString(), 200),
        body: _short(v[4].asString(), 2000),
        actions: [for (var i = 0; i + 1 < actions.length && i < 12; i += 2) (actions[i], _short(actions[i + 1], 60))],
        urgency: Urgency.values[(hints['urgency'].integer ?? 1).clamp(0, 2)],
        desktopEntry: entry == null || entry.isEmpty ? null : entry,
        transient: hints['transient'].boolean ?? (hints['transient'].integer ?? 0) != 0,
        resident: hints['resident'].boolean ?? false,
        progress: progress?.clamp(0, 100),
        timeout: ms < 0 ? null : Duration(milliseconds: ms),
        time: DateTime.now(),
      ),
    );
  }

  static String _short(String s, int max) => s.length <= max ? s : '${s.characters.take(max)}…';

  /// Names stay names; `file:` addresses become paths.
  static String _iconPath(String s) {
    if (!s.startsWith('file:')) return s;
    try {
      return Uri.parse(s).toFilePath();
    } catch (_) {
      return '';
    }
  }

  @override
  void dispose() {
    for (final t in _timers.values) {
      t.cancel();
    }
    super.dispose();
  }
}
