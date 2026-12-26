import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:flutter/services.dart';

import 'applets/appearance.dart';
import 'applets/battery.dart';
import 'applets/bluetooth.dart';
import 'applets/brightness.dart';
import 'applets/clock.dart';
import 'applets/control_center.dart';
import 'applets/keyboard.dart';
import 'applets/sound.dart';
import 'applets/wifi.dart';
import 'host.dart';
import 'services/audio.dart';
import 'services/bluetooth.dart';
import 'services/brightness.dart';
import 'services/keyboard.dart';
import 'services/network.dart';
import 'services/power.dart';
import 'services/time.dart';

/// The applets Klara comes with, and the services behind them.
class KlaraApplets {
  KlaraApplets({required this.keyboard, this.scale, DBusClient? system, AudioService? audio, File? file}) : _bus = system ?? DBusClient.system(introspectable: false) {
    this.audio = audio ?? AudioService();
    host = AppletHost([battery, bluetooth, wifi, sound, brightness, input, appearance, controlCenter, clock], file: file);
  }

  final DBusClient _bus;
  final KeyboardService keyboard;
  final DisplayScale? scale;
  late final AudioService audio;
  late final NetworkService _network = NetworkService(_bus);
  late final BluetoothService _bluetooth = BluetoothService(_bus);
  late final BrightnessService _brightness = BrightnessService(_bus);
  late final PowerService _power = PowerService(_bus);
  late final TimeService _time = TimeService(_bus);

  late final wifi = WifiApplet(_network);
  late final bluetooth = BluetoothApplet(_bluetooth);
  late final sound = SoundApplet(audio);
  late final brightness = BrightnessApplet(_brightness, scale: scale);
  late final battery = BatteryApplet(_power);
  late final input = KeyboardApplet(keyboard);
  late final clock = ClockApplet(_time);
  final appearance = AppearanceApplet();
  final controlCenter = ControlCenterApplet();

  late final AppletHost host;

  /// Volume and brightness keys. True when [e] was one.
  bool handleKey(KeyEvent e) {
    final VoidCallback? act = switch (e.logicalKey) {
      LogicalKeyboardKey.audioVolumeUp => () => sound.step(1),
      LogicalKeyboardKey.audioVolumeDown => () => sound.step(-1),
      LogicalKeyboardKey.brightnessUp => () => brightness.step(1),
      LogicalKeyboardKey.brightnessDown => () => brightness.step(-1),
      LogicalKeyboardKey.audioVolumeMute => () {
          if (e is! KeyDownEvent || !sound.available) return;
          final on = sound.muted;
          sound.toggleMuted();
          host.showLevel(on ? sound.glyphFor(audio.output!.level) : sound.glyphFor(0), on ? audio.output!.level : 0);
        },
      LogicalKeyboardKey.microphoneVolumeMute => () {
          final mic = audio.input;
          if (e is KeyDownEvent && mic != null) sound.run(() => audio.setMuted(mic, !mic.muted, input: true));
        },
      _ => null,
    };
    if (act == null) return false;
    if (e is! KeyUpEvent) act();
    return true;
  }

  Future<void> dispose() async {
    host.dispose(); // the applets with it
    for (final s in [_network, _bluetooth, _brightness, _power, _time, audio, keyboard]) {
      s.dispose();
    }
    await _bus.close();
  }
}
