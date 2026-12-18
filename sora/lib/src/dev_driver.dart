import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Development driver (debug builds only): lets `sora/tool/drive.dart`
/// feed pointer and key events into Sora and take screenshots through the
/// Dart VM service, so the shell can be tested exactly, without OS-level
/// input automation (which breaks under WSLg scaling).
///
/// Extensions:
/// * `ext.klara.pointer` – `kind` (down|move|up|hover|scroll), `x`, `y`,
///   `buttons` (1 primary, 2 secondary), `dy` (scroll)
/// * `ext.klara.key` – `key` (logical key label, e.g. `Enter`, `a`,
///   `Arrow Down`), `ctrl`, `shift`, `alt`, `meta` (true/false)
/// * `ext.klara.type` – `text`: inserts text into the focused text field
/// * `ext.klara.screenshot` – returns base64 PNG of the whole view
void registerDevDriver() {
  if (!kDebugMode) return;
  var lastTime = Duration.zero;
  Duration now() {
    final t = Duration(microseconds: DateTime.now().microsecondsSinceEpoch);
    lastTime = t > lastTime ? t : lastTime + const Duration(microseconds: 1);
    return lastTime;
  }

  var buttons = 0;
  var pointer = 1000;
  var device = 77;
  developer.registerExtension('ext.klara.pointer', (method, p) async {
    final view = WidgetsBinding.instance.platformDispatcher.implicitView!;
    final pos = Offset(double.parse(p['x']!), double.parse(p['y']!));
    final b = int.tryParse(p['buttons'] ?? '') ?? kPrimaryButton;
    final PointerEvent ev;
    switch (p['kind']) {
      case 'down':
        buttons = b;
        pointer++;
        ev = PointerDownEvent(timeStamp: now(), pointer: pointer, device: device, kind: PointerDeviceKind.mouse, position: pos, buttons: b, viewId: view.viewId);
      case 'move':
        ev = buttons == 0
            ? PointerHoverEvent(timeStamp: now(), device: device, kind: PointerDeviceKind.mouse, position: pos, viewId: view.viewId)
            : PointerMoveEvent(timeStamp: now(), pointer: pointer, device: device, kind: PointerDeviceKind.mouse, position: pos, buttons: buttons, viewId: view.viewId);
      case 'up':
        buttons = 0;
        ev = PointerUpEvent(timeStamp: now(), pointer: pointer, device: device, kind: PointerDeviceKind.mouse, position: pos, viewId: view.viewId);
      case 'scroll':
        ev = PointerScrollEvent(timeStamp: now(), device: device, kind: PointerDeviceKind.mouse, position: pos, scrollDelta: Offset(0, double.parse(p['dy'] ?? '40')), viewId: view.viewId);
      default:
        ev = PointerHoverEvent(timeStamp: now(), device: device, kind: PointerDeviceKind.mouse, position: pos, viewId: view.viewId);
    }
    GestureBinding.instance.handlePointerEvent(ev);
    return developer.ServiceExtensionResponse.result('{}');
  });

  developer.registerExtension('ext.klara.key', (method, p) async {
    final label = p['key']!;
    final key = _logical(label);
    final mods = <LogicalKeyboardKey, PhysicalKeyboardKey>{
      if (p['ctrl'] == 'true') LogicalKeyboardKey.controlLeft: PhysicalKeyboardKey.controlLeft,
      if (p['shift'] == 'true') LogicalKeyboardKey.shiftLeft: PhysicalKeyboardKey.shiftLeft,
      if (p['alt'] == 'true') LogicalKeyboardKey.altLeft: PhysicalKeyboardKey.altLeft,
      if (p['meta'] == 'true') LogicalKeyboardKey.metaLeft: PhysicalKeyboardKey.metaLeft,
    };
    void send(ui.KeyEventType type, LogicalKeyboardKey l, PhysicalKeyboardKey ph, String? ch) {
      final t = now();
      final KeyEvent ev = type == ui.KeyEventType.down
          ? KeyDownEvent(physicalKey: ph, logicalKey: l, character: ch, timeStamp: t)
          : KeyUpEvent(physicalKey: ph, logicalKey: l, timeStamp: t);
      // Same order as KeyEventManager: global handlers, then focus.
      final handled = HardwareKeyboard.instance.handleKeyEvent(ev);
      if (!handled) ServicesBinding.instance.keyEventManager.keyMessageHandler?.call(KeyMessage([ev], null));
    }

    final physical = _physical(key);
    final ch = label.length == 1 ? label : null;
    mods.forEach((l, ph) => send(ui.KeyEventType.down, l, ph, null));
    send(ui.KeyEventType.down, key, physical, mods.isEmpty || mods.length == 1 && p['shift'] == 'true' ? ch : null);
    send(ui.KeyEventType.up, key, physical, null);
    mods.forEach((l, ph) => send(ui.KeyEventType.up, l, ph, null));
    return developer.ServiceExtensionResponse.result('{}');
  });

  developer.registerExtension('ext.klara.type', (method, p) async {
    // The focused EditableText anywhere in the tree.
    EditableTextState? state;
    void visit(Element e) {
      if (state != null) return;
      if (e is StatefulElement && e.state is EditableTextState) {
        final st = e.state as EditableTextState;
        if (st.widget.focusNode.hasFocus) {
          state = st;
          return;
        }
      }
      e.visitChildren(visit);
    }

    WidgetsBinding.instance.rootElement?.visitChildren(visit);
    final s = state;
    if (s == null) return developer.ServiceExtensionResponse.error(developer.ServiceExtensionResponse.extensionError, 'no text field focused');
    final text = p['text'] ?? '';
    final v = s.textEditingValue;
    final sel = v.selection.isValid ? v.selection : TextSelection.collapsed(offset: v.text.length);
    final next = v.replaced(sel, text).copyWith(selection: TextSelection.collapsed(offset: sel.start + text.length));
    s.userUpdateTextEditingValue(next, SelectionChangedCause.keyboard);
    return developer.ServiceExtensionResponse.result(jsonEncode({'before': '${v.text} [${v.selection.baseOffset},${v.selection.extentOffset}] ctrl=[${s.widget.controller.selection.baseOffset},${s.widget.controller.selection.extentOffset}]', 'after': s.textEditingValue.text}));
  });

  developer.registerExtension('ext.klara.screenshot', (method, p) async {
    final view = RendererBinding.instance.renderViews.first;
    final layer = view.debugLayer! as OffsetLayer;
    final size = view.size;
    final image = await layer.toImage(Offset.zero & size, pixelRatio: double.tryParse(p['ratio'] ?? '') ?? 1);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    return developer.ServiceExtensionResponse.result(jsonEncode({'png': base64Encode(bytes!.buffer.asUint8List())}));
  });
}

LogicalKeyboardKey _logical(String label) {
  for (final k in LogicalKeyboardKey.knownLogicalKeys) {
    if (k.keyLabel.toLowerCase() == label.toLowerCase() || k.debugName?.toLowerCase() == label.toLowerCase()) return k;
  }
  return LogicalKeyboardKey(label.codeUnitAt(0));
}

PhysicalKeyboardKey _physical(LogicalKeyboardKey l) {
  final label = l.keyLabel.toLowerCase();
  for (final p in PhysicalKeyboardKey.knownPhysicalKeys) {
    final n = (p.debugName ?? '').toLowerCase();
    if (n == label || n == 'key $label' || n == 'digit $label') return p;
  }
  return PhysicalKeyboardKey(0x70000 + (l.keyId & 0xffff));
}
