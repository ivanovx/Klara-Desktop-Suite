import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:dbus/dbus.dart';
import 'package:flutter/widgets.dart';

import 'bus_object.dart';

/// A picture that came over D-Bus as raw pixels.
@immutable
class Pixels {
  const Pixels._(this.width, this.height, this.rgba);

  final int width;
  final int height;

  /// Premultiplied, as the engine wants it.
  final Uint8List rgba;

  /// Icons and avatars; anything larger is not one.
  static const maxSide = 1024;

  /// `(iiibiiay)`: width, height, row stride, alpha, bits, channels, data —
  /// the `image-data` hint of a notification.
  static Pixels? fromHint(DBusValue? v) {
    if (v is! DBusStruct || v.signature.value != '(iiibiiay)') return null;
    final [w_, h_, stride_, _, bits, channels_, data] = v.children;
    final w = w_.integer!, h = h_.integer!, stride = stride_.integer!, n = channels_.integer!;
    if (bits.integer != 8 || (n != 3 && n != 4) || !_sane(w, h) || stride < w * n) return null;
    final src = Uint8List.fromList(data.asByteArray().toList());
    // The last row may come without its padding.
    if (src.length < stride * (h - 1) + w * n) return null;
    final out = Uint8List(w * h * 4);
    for (var y = 0, o = 0; y < h; y++) {
      for (var x = 0, i = y * stride; x < w; x++, i += n, o += 4) {
        _put(out, o, src[i], src[i + 1], src[i + 2], n == 4 ? src[i + 3] : 255);
      }
    }
    return Pixels._(w, h, out);
  }

  /// `a(iiay)`: the same icon in some sizes, ARGB in network order. Takes the
  /// smallest that is at least [size] high, else the largest.
  static Pixels? fromIcons(DBusValue? v, {int size = 32}) {
    if (v is! DBusArray || v.childSignature.value != '(iiay)') return null;
    (int, int, DBusValue)? best;
    for (final c in v.children) {
      final [w_, h_, data] = c.asStruct();
      final w = w_.integer!, h = h_.integer!;
      if (!_sane(w, h) || (data as DBusArray).children.length != w * h * 4) continue;
      final b = best?.$2 ?? 0;
      if (b < size ? h > b : h >= size && h < b) best = (w, h, data);
    }
    if (best == null) return null;
    final (w, h, data) = best;
    final src = Uint8List.fromList(data.asByteArray().toList());
    final out = Uint8List(src.length);
    for (var i = 0; i < src.length; i += 4) {
      _put(out, i, src[i + 1], src[i + 2], src[i + 3], src[i]);
    }
    return Pixels._(w, h, out);
  }

  static bool _sane(int w, int h) => w > 0 && h > 0 && w <= maxSide && h <= maxSide;

  static void _put(Uint8List out, int at, int r, int g, int b, int a) {
    out[at] = r * a ~/ 255;
    out[at + 1] = g * a ~/ 255;
    out[at + 2] = b * a ~/ 255;
    out[at + 3] = a;
  }

  Future<ui.Image> decode() {
    final c = Completer<ui.Image>();
    ui.decodeImageFromPixels(rgba, width, height, ui.PixelFormat.rgba8888, c.complete);
    return c.future;
  }
}

/// Shows [pixels] in a square.
class PixelsView extends StatefulWidget {
  const PixelsView(this.pixels, {super.key, required this.size});

  final Pixels pixels;
  final double size;

  @override
  State<PixelsView> createState() => _PixelsViewState();
}

class _PixelsViewState extends State<PixelsView> {
  ui.Image? _image;

  @override
  void initState() {
    super.initState();
    _decode();
  }

  @override
  void didUpdateWidget(PixelsView old) {
    super.didUpdateWidget(old);
    if (old.pixels != widget.pixels) _decode();
  }

  Future<void> _decode() async {
    final p = widget.pixels;
    final image = await p.decode();
    if (!mounted || p != widget.pixels) return image.dispose();
    setState(() {
      _image?.dispose();
      _image = image;
    });
  }

  @override
  void dispose() {
    _image?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox.square(dimension: widget.size, child: RawImage(image: _image, fit: BoxFit.contain, filterQuality: FilterQuality.medium));
}
