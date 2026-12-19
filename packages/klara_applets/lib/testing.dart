/// Stand-ins for the system services, for tests and for looking at applets on
/// a computer that has none of them.
library;

import 'dart:io';

import 'package:dbus/dbus.dart';

import 'klara_applets.dart';

export 'fakes.dart';

/// The standard applets with nothing behind them.
KlaraApplets offlineApplets(Directory dir, {DBusClient? system, AudioService? audio}) => KlaraApplets(
      system: system ?? DBusClient(DBusAddress('unix:path=${dir.path}/no-bus')),
      audio: audio ?? AudioService(socket: '${dir.path}/no-sound'),
      file: File('${dir.path}/applets.json'),
      keyboard: KeyboardService(
        file: File('${dir.path}/keyboard.json'),
        systemDefault: File('${dir.path}/none'),
        configure: ({required layouts, required variants, required options, required rate, required delay}) async => true,
        select: (_) async {},
      ),
    );
