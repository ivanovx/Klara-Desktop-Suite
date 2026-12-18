/// Klara Finder: the file manager that runs inside the shell process.
///
/// * [FinderService] – one per shell; owns Finder windows, desktop icons and
///   Quick Look, and handles the Finder menus and keyboard.
/// * [FinderView] – the body of a Finder window.
/// * [DesktopIcons] – the live desktop layer.
/// * [QuickLookOverlay] – the preview panel.
library;

export 'src/desktop_icons.dart';
export 'src/file_icon.dart';
export 'src/finder_service.dart';
export 'src/finder_state.dart';
export 'src/finder_view.dart';
export 'src/finder_panels.dart';
export 'src/interactions.dart';
export 'src/quick_look.dart';
