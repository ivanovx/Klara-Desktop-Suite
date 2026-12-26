/// Klara as other programs see it on the session D-Bus: the services
/// freedesktop.org describes, so a program written for any Linux desktop
/// finds what it looks for.
///
/// [FreedesktopServices] owns the connection and all of them.
library;

export 'src/bus_object.dart';
export 'src/file_manager.dart';
export 'src/media.dart';
export 'src/media_applet.dart';
export 'src/notifications.dart';
export 'src/notifications_view.dart';
export 'src/pixels.dart';
export 'src/screen_saver.dart';
export 'src/services.dart';
export 'src/status_items.dart';
export 'src/status_item_applet.dart';
