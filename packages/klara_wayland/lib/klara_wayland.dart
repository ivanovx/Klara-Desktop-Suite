/// Klara compositor backend: [WaylandShell] drives real Wayland clients
/// through the `klara/shell` platform channel, and [ClientSurface] shows a
/// client: through a transparent hole, or painted from its [ClientPictures].
library;

export 'src/client_pictures.dart';
export 'src/client_surface.dart';
export 'src/wayland_shell.dart';
