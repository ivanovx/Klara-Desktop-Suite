import 'dart:async';

import 'package:dbus/dbus.dart';
import 'package:flutter/foundation.dart';
import 'package:klara_applets/klara_applets.dart';

import 'file_manager.dart';
import 'media.dart';
import 'media_applet.dart';
import 'notifications.dart';
import 'notifications_view.dart';
import 'screen_saver.dart';
import 'status_item_applet.dart';
import 'status_items.dart';

/// All of them on one connection to the session bus, and their applets in
/// [applets].
class FreedesktopServices {
  FreedesktopServices({required this.applets, required this.notifications, required this.files, required this.screenSaver, NotificationIcon? iconOf, DBusClient Function()? connect})
      : _connect = connect ?? DBusClient.session {
    notificationsApplet = iconOf == null ? NotificationsApplet(notifications) : NotificationsApplet(notifications, iconOf: iconOf);
    applets
      ..add(mediaApplet, before: 'appearance')
      ..add(notificationsApplet, before: 'control_center');
  }

  final AppletHost applets;
  final NotificationService notifications;
  final FileManagerService files;
  final ScreenSaverService screenSaver;
  final DBusClient Function() _connect;

  final MediaService media = MediaService();
  late final MediaApplet mediaApplet = MediaApplet(media);
  late final NotificationsApplet notificationsApplet;
  late final StatusItemsService statusItems = StatusItemsService(onAdded: _itemAdded, onRemoved: _itemRemoved);
  final Map<StatusItem, StatusItemApplet> _itemApplets = {};

  DBusClient? _client;
  StreamSubscription<DBusNameOwnerChangedEvent>? _owners;
  bool _disposed = false;

  /// Names we got.
  final Set<String> names = {};

  Future<void> start() async {
    try {
      final client = _client = _connect();
      await client.ping();
      _owners = client.nameOwnerChanged.listen(_onOwner, onError: (Object _) {});
      // First the objects: whoever sees a name calls it at once.
      final offers = {
        NotificationService.busName: [notifications.object],
        FileManagerService.busName: [files.object],
        ScreenSaverService.busName: screenSaver.objects,
        StatusItemsService.busName: [statusItems.object],
      };
      for (final MapEntry(key: name, value: objects) in offers.entries) {
        for (final o in objects) {
          await client.registerObject(o);
        }
        final r = await client.requestName(name, flags: const {DBusRequestNameFlag.doNotQueue});
        if (r == DBusRequestNameReply.primaryOwner) {
          names.add(name);
        } else {
          debugPrint('[D-Bus] $name belongs to another program');
        }
      }
      if (_disposed) return;
      notificationsApplet.missing = names.contains(NotificationService.busName) ? null : 'Another program shows the notifications.';
      await media.start(client);
    } catch (e) {
      debugPrint('[D-Bus] no session bus: $e');
      if (!_disposed) notificationsApplet.missing = 'There is no session D-Bus.';
    }
  }

  void _onOwner(DBusNameOwnerChangedEvent e) {
    if (_disposed) return;
    media.ownerChanged(e.name, e.newOwner != null);
    if (e.newOwner == null) {
      screenSaver.gone(e.name);
      statusItems.gone(e.name);
    }
  }

  void _itemAdded(StatusItem item) {
    // Two icons of one program need two places.
    final base = 'item.${item.id.isEmpty ? item.title : item.id}';
    var id = base;
    for (var n = 2; applets.byId(id) != null; n++) {
      id = '$base#$n';
    }
    final a = _itemApplets[item] = StatusItemApplet(item, id);
    applets.add(a);
  }

  void _itemRemoved(StatusItem item) {
    final a = _itemApplets.remove(item);
    if (a == null) return;
    a.closePanel();
    applets.remove(a.id);
  }

  /// Before [applets] is disposed or after, both are fine: the applets in it
  /// are its own.
  Future<void> dispose() async {
    _disposed = true;
    _owners?.cancel().catchError((Object _) {});
    statusItems.dispose();
    media.dispose();
    notifications.dispose();
    screenSaver.dispose();
    await _client?.close();
  }
}
