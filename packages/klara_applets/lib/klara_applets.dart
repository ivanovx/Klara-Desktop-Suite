/// Klara Applets: the items on the right of the Pane.
///
/// An [Applet] is the contract the Pane, Control Centre and System Settings
/// work with; [AppletBase] holds what all applets share; each applet adds its
/// own behaviour; [AppletHost] owns them, their order and what is remembered.
library;

export 'src/applet.dart';
export 'src/applets/appearance.dart';
export 'src/applets/battery.dart';
export 'src/applets/bluetooth.dart';
export 'src/applets/brightness.dart';
export 'src/applets/clock.dart';
export 'src/applets/control_center.dart';
export 'src/applets/keyboard.dart';
export 'src/applets/sound.dart';
export 'src/applets/wifi.dart';
export 'src/glyphs.dart';
export 'src/host.dart';
export 'src/hud.dart';
export 'src/panel.dart';
export 'src/services/audio.dart';
export 'src/services/bluetooth.dart';
export 'src/services/brightness.dart';
export 'src/services/bus.dart';
export 'src/services/keyboard.dart';
export 'src/services/network.dart';
export 'src/services/power.dart';
export 'src/services/time.dart';
export 'src/settings.dart';
export 'src/standard.dart';
