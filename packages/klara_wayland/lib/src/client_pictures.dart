import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Latest picture of every client, sent by the compositor on `klara/frames`
/// (see `klara/src/capture.hpp`). Used wherever Sora cannot show the client
/// itself through a hole: Exposé, Genie, Space slides, thumbnails.
class ClientPictures {
  ClientPictures({
    BasicMessageChannel<ByteData?> channel = const BasicMessageChannel('klara/frames', BinaryCodec()),
  }) : _channel = channel {
    _channel.setMessageHandler(_onFrame);
  }

  static const _header = 12;

  final BasicMessageChannel<ByteData?> _channel;
  final Map<int, ValueNotifier<ui.Image?>> _pictures = {};
  final Set<int> _decoding = {};

  /// Newest frame that arrived while its predecessor was being decoded.
  final Map<int, ByteData> _waiting = {};
  bool _disposed = false;

  /// Current picture of [clientId]; null until the first one arrives.
  ValueListenable<ui.Image?> of(int clientId) => _pictures.putIfAbsent(clientId, () => ValueNotifier(null));

  Future<ByteData?> _onFrame(ByteData? message) async {
    if (_disposed || message == null || message.lengthInBytes < _header) return null;
    final id = message.getUint32(0, Endian.little);
    if (_decoding.contains(id)) {
      _waiting[id] = message;
    } else {
      unawaited(_decode(id, message));
    }
    return null;
  }

  Future<void> _decode(int id, ByteData message) async {
    final w = message.getUint32(4, Endian.little), h = message.getUint32(8, Endian.little);
    if (w == 0 || h == 0 || message.lengthInBytes != _header + w * h * 4) return;
    _decoding.add(id);
    final done = Completer<ui.Image>();
    ui.decodeImageFromPixels(
      message.buffer.asUint8List(message.offsetInBytes + _header, w * h * 4),
      w,
      h,
      ui.PixelFormat.bgra8888,
      done.complete,
    );
    final image = await done.future;
    _decoding.remove(id);
    if (_disposed) {
      image.dispose();
      return;
    }
    final slot = of(id) as ValueNotifier<ui.Image?>;
    final old = slot.value;
    slot.value = image;
    old?.dispose();
    final next = _waiting.remove(id);
    if (next != null) unawaited(_decode(id, next));
  }

  /// Drop the picture of a client that is gone.
  void forget(int clientId) {
    _waiting.remove(clientId);
    final slot = _pictures.remove(clientId);
    final image = slot?.value;
    slot?.value = null;
    image?.dispose();
  }

  void dispose() {
    _disposed = true;
    _channel.setMessageHandler(null);
    for (final id in _pictures.keys.toList()) {
      forget(id);
    }
  }
}

/// A client's latest picture, e.g. as a Dock thumbnail.
class ClientPicture extends StatelessWidget {
  const ClientPicture({super.key, required this.picture, this.fit = BoxFit.fill});

  final ValueListenable<ui.Image?> picture;
  final BoxFit fit;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
        valueListenable: picture,
        builder: (context, image, _) => image == null
            ? const SizedBox.expand()
            : SizedBox.expand(
                child: RawImage(image: image, fit: fit, alignment: Alignment.topCenter, filterQuality: FilterQuality.medium),
              ),
      );
}
