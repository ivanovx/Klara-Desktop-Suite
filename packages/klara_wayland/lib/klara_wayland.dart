/// Klara compositor backend: [WaylandShell] drives real Wayland clients
/// through the `klara/shell` platform channel, and [ClientSurface] cuts the
/// transparent hole through which the compositor shows a client.
library;

export 'src/client_pictures.dart';
export 'src/client_surface.dart';
export 'src/wayland_shell.dart';
