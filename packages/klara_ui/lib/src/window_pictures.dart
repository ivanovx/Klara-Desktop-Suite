import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

/// Small pictures of whole windows, by window id, for places that show a
/// window which is not on screen: its tile in the Dock, the Spaces bar. The
/// window layer takes them; others must not dispose the images.
class WindowPictures extends ChangeNotifier {
  final Map<int, ui.Image> _images = {};

  ui.Image? operator [](int windowId) => _images[windowId];

  void put(int windowId, ui.Image image) {
    _images[windowId]?.dispose();
    _images[windowId] = image;
    notifyListeners();
  }

  void remove(int windowId) {
    final old = _images.remove(windowId);
    if (old == null) return;
    old.dispose();
    notifyListeners();
  }

  @override
  void dispose() {
    for (final i in _images.values) {
      i.dispose();
    }
    _images.clear();
    super.dispose();
  }
}
