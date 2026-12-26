import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

/// One the user can choose. Without a [file] it is the painted one.
@immutable
class WallpaperChoice {
  const WallpaperChoice(this.id, this.name, [this.file]);

  /// The file name; it stays the same wherever Klara is installed.
  final String id;
  final String name;
  final File? file;
}

/// The wallpapers there are, and the chosen one.
class Wallpapers extends ChangeNotifier {
  Wallpapers({List<String>? folders, required String chosen, required this.onChosen}) : _chosen = chosen {
    choices = [const WallpaperChoice('', 'Klara Dunes'), ..._find(folders ?? _folders())];
    _measure();
  }

  late final List<WallpaperChoice> choices;

  /// Remembers the choice.
  final void Function(String id) onChosen;

  String _chosen;
  Brightness _top = Brightness.dark;
  bool _disposed = false;

  /// The painted one if the chosen file is gone.
  WallpaperChoice get current => choices.firstWhere((c) => c.id == _chosen, orElse: () => choices.first);

  /// Of the strip under the Pane: dark takes white text.
  Brightness get topBrightness => _top;

  void choose(WallpaperChoice c) {
    if (c.id == _chosen) return;
    _chosen = c.id;
    onChosen(c.id);
    notifyListeners();
    _measure();
  }

  static List<String> _folders() {
    final set = Platform.environment['KLARA_WALLPAPERS'] ?? '';
    return set.isNotEmpty ? set.split(':') : const ['wallpapers', '../wallpapers'];
  }

  static List<WallpaperChoice> _find(List<String> folders) {
    final files = <String, File>{};
    for (final d in folders) {
      try {
        for (final f in Directory(d).listSync().whereType<File>()) {
          final name = f.uri.pathSegments.last;
          if (RegExp(r'\.(jpe?g|png|webp)$', caseSensitive: false).hasMatch(name)) files.putIfAbsent(name, () => f);
        }
      } on FileSystemException {
        continue; // not here
      }
    }
    final count = <String, int>{};
    return [
      for (final id in files.keys.toList()..sort())
        () {
          final name = nameOf(id);
          final n = count[name] = (count[name] ?? 0) + 1;
          return WallpaperChoice(id, n == 1 ? name : '$name $n', files[id]);
        }(),
    ];
  }

  /// `daniel-sessler-C6l894Q7wpI-unsplash.jpg` → `Daniel Sessler`.
  static String nameOf(String file) {
    final base = file.substring(0, file.lastIndexOf('.'));
    final by = RegExp(r'^(.+)-[A-Za-z0-9_-]{11}-unsplash$').firstMatch(base)?[1] ?? base;
    return [for (final w in by.split(RegExp('[-_ ]+'))) if (w.isNotEmpty) w[0].toUpperCase() + w.substring(1)].join(' ');
  }

  Future<void> _measure() async {
    final c = current;
    var top = Brightness.dark;
    if (c.file case final f?) {
      try {
        final codec = await ui.instantiateImageCodec(await f.readAsBytes(), targetWidth: 64);
        final image = (await codec.getNextFrame()).image;
        final data = await image.toByteData();
        top = brightnessOf(data!, image.width, image.height);
        image.dispose();
        codec.dispose();
      } catch (e) {
        debugPrint('[Wallpaper] ${f.path}: $e');
      }
    }
    if (_disposed || c.id != current.id || top == _top) return;
    _top = top;
    notifyListeners();
  }

  /// Of the upper edge of an RGBA picture as it shows on a 16:10 screen.
  static Brightness brightnessOf(ByteData d, int w, int h) {
    final from = ((h - w / 1.6) / 2).clamp(0, h - 1).floor(); // cut off by BoxFit.cover
    final to = (from + 3).clamp(1, h);
    var sum = 0.0;
    for (var i = from * w * 4; i < to * w * 4; i += 4) {
      sum += 0.299 * d.getUint8(i) + 0.587 * d.getUint8(i + 1) + 0.114 * d.getUint8(i + 2);
    }
    return sum / ((to - from) * w) > 150 ? Brightness.light : Brightness.dark;
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// Gives the wallpaper to everything that shows it.
class WallpaperScope extends InheritedNotifier<Wallpapers> {
  const WallpaperScope({super.key, required Wallpapers wallpapers, required super.child}) : super(notifier: wallpapers);

  /// Null on the login screen: nobody has chosen there yet.
  static Wallpapers? of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<WallpaperScope>()?.notifier;
}
