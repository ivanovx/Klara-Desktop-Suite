import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Typing into text fields from plain key events.
///
/// Flutter normally leaves this to a text input plugin of the platform. Klara
/// is the platform and sends keys only, so this stands in: keys that nothing
/// in the focus tree wanted become text. Moving, deleting and shortcuts are
/// the framework's own. No input methods (compose, CJK) yet.
class KeyboardTextInput with TextInputControl {
  KeyboardTextInput._();

  static final KeyboardTextInput _instance = KeyboardTextInput._();

  static void install() {
    TextInput.setInputControl(_instance);
    FocusManager.instance.addLateKeyEventHandler(_instance._onKey);
  }

  static void uninstall() {
    FocusManager.instance.removeLateKeyEventHandler(_instance._onKey);
    TextInput.restorePlatformInputControl();
    _instance._client = null;
  }

  TextInputClient? _client;
  TextInputConfiguration _config = const TextInputConfiguration();
  TextEditingValue _value = TextEditingValue.empty;

  @override
  void attach(TextInputClient client, TextInputConfiguration configuration) {
    _client = client;
    _config = configuration;
    _value = client.currentTextEditingValue ?? TextEditingValue.empty;
  }

  @override
  void detach(TextInputClient client) {
    if (_client == client) _client = null;
  }

  @override
  void updateConfig(TextInputConfiguration configuration) => _config = configuration;

  @override
  void setEditingState(TextEditingValue value) => _value = value;

  KeyEventResult _onKey(KeyEvent e) {
    final client = _client;
    final kb = HardwareKeyboard.instance;
    if (client == null || e is KeyUpEvent || _config.readOnly || kb.isControlPressed || kb.isMetaPressed || kb.isAltPressed) {
      return KeyEventResult.ignored;
    }
    final enter = e.logicalKey == LogicalKeyboardKey.enter || e.logicalKey == LogicalKeyboardKey.numpadEnter;
    if (enter && _config.inputType != TextInputType.multiline) {
      if (e is KeyDownEvent) client.performAction(_config.inputAction);
      return KeyEventResult.handled;
    }
    final text = enter ? '\n' : e.character;
    if (text == null || text.isEmpty || (!enter && text.runes.any((r) => r < 0x20 || r == 0x7f))) return KeyEventResult.ignored;
    final at = _value.selection.isValid ? _value.selection : TextSelection.collapsed(offset: _value.text.length);
    _value = TextEditingValue(
      text: _value.text.replaceRange(at.start, at.end, text),
      selection: TextSelection.collapsed(offset: at.start + text.length),
    );
    TextInput.updateEditingValue(_value);
    return KeyEventResult.handled;
  }
}
