import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

/// What one client looks like, as the compositor last sent it: a texture that
/// changes by itself, or an [image] where the compositor has no GPU.
class ClientPicture extends ChangeNotifier {
  ui.Image? _image;
  ui.Image? get image => _image;

  /// The texture with the client's id has the picture.
  bool get isTexture => _isTexture;
  bool _isTexture = false;

  bool get isEmpty => !_isTexture && _image == null;

  /// Size in pixels.
  Size get pixels => _pixels;
  Size _pixels = Size.zero;

  /// Pixels per logical pixel.
  double get scale => _scale;
  double _scale = 1;

  /// Serial of the last layout the compositor had seen when it took the
  /// picture, -1 while there is none.
  int get serial => _serial;
  int _serial = -1;

  Future<void> _arriving = Future.value();

  /// Done when everything received so far can be painted.
  Future<void> get arrived => _arriving;

  final List<(int, Completer<void>)> _waiting = [];
  bool _disposed = false;

  /// Done when there is a picture taken after layout [serial] was seen.
  Future<void> reach(int serial) {
    if (_serial >= serial) return Future.value();
    final c = Completer<void>();
    _waiting.add((serial, c));
    return c.future;
  }

  void _show(ui.Image? image, Size pixels, int serial, int scale) {
    if (_disposed) {
      image?.dispose();
      return;
    }
    _image?.dispose();
    _image = image;
    _isTexture = image == null;
    _pixels = pixels;
    _serial = serial;
    if (scale > 0) _scale = scale.toDouble();
    _waiting.removeWhere((w) {
      if (w.$1 > serial) return false;
      w.$2.complete();
      return true;
    });
    notifyListeners();
  }

  /// Nobody paints it: give the memory back.
  void clear() {
    if (isEmpty) return;
    _image?.dispose();
    _image = null;
    _isTexture = false;
    _serial = -1;
  }

  @override
  void dispose() {
    _disposed = true;
    _image?.dispose();
    _image = null;
    for (final w in _waiting) {
      w.$2.complete();
    }
    _waiting.clear();
    super.dispose();
  }
}

/// Receives the pictures of clients (channel `klara/content`, see
/// `klara/src/content.cc`).
class ClientPictures {
  ClientPictures({BinaryMessenger? messenger, this.onRemoved})
      : _messenger = messenger ?? ServicesBinding.instance.defaultBinaryMessenger {
    _messenger.setMessageHandler(channel, _receive);
  }

  /// The picture of this client is painted no more.
  final void Function(int clientId)? onRemoved;

  static const channel = 'klara/content';
  static const headerBytes = 32;

  final BinaryMessenger _messenger;
  final Map<int, ClientPicture> _all = {};

  ClientPicture of(int clientId) => _all.putIfAbsent(clientId, ClientPicture.new);

  void remove(int clientId) {
    final picture = _all.remove(clientId);
    if (picture == null) return;
    if (picture.isTexture) onRemoved?.call(clientId);
    picture.dispose();
  }

  /// The answer asks for the next picture, so it waits until this one is on
  /// its way to the screen.
  Future<ByteData?> _receive(ByteData? m) async {
    if (m == null || m.lengthInBytes < headerBytes) return null;
    int u32(int i) => m.getUint32(i * 4, Endian.host);
    final id = u32(0), serial = u32(1), width = u32(2), height = u32(3), scale = u32(4);
    if (width == 0 || height == 0) return null;
    final size = Size(width.toDouble(), height.toDouble());
    if (u32(5) == 1) {
      of(id)._show(null, size, serial, scale);
      return null;
    }
    if (m.lengthInBytes < headerBytes + width * height * 4) return null;
    final picture = of(id);
    final done = picture._arriving.then((_) async {
      try {
        final pixels = Uint8List.sublistView(m, headerBytes, headerBytes + width * height * 4);
        picture._show(await _decode(pixels, width, height), size, serial, scale);
      } catch (e) {
        debugPrint('[ClientPictures] client $id: $e');
      }
    });
    picture._arriving = done;
    await done;
    if (SchedulerBinding.instance.hasScheduledFrame) await SchedulerBinding.instance.endOfFrame;
    return null;
  }

  static Future<ui.Image> _decode(Uint8List pixels, int width, int height) async {
    final buffer = await ui.ImmutableBuffer.fromUint8List(pixels);
    final descriptor = ui.ImageDescriptor.raw(buffer, width: width, height: height, pixelFormat: ui.PixelFormat.bgra8888);
    final codec = await descriptor.instantiateCodec();
    final frame = await codec.getNextFrame();
    codec.dispose();
    descriptor.dispose();
    buffer.dispose();
    return frame.image;
  }

  void dispose() {
    _messenger.setMessageHandler(channel, null);
    for (final p in _all.values) {
      p.dispose();
    }
    _all.clear();
  }
}
