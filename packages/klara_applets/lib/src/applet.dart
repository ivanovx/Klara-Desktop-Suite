import 'dart:async';

import 'package:dbus/dbus.dart';
import 'package:flutter/widgets.dart';

import 'panel.dart';

/// When an applet has a place in the Pane.
enum AppletShow {
  always('Always'),
  whenActive('When Active'),
  never("Don't Show");

  const AppletShow(this.label);
  final String label;
}

/// What an applet needs to draw itself in the Pane.
@immutable
class AppletStyle {
  const AppletStyle({required this.color, required this.text});

  final Color color;
  final TextStyle text;
}

/// Where applets keep their preferences; the host writes them to disk.
abstract interface class AppletStore {
  Object? read(String applet, String key);
  void write(String applet, String key, Object? value);
}

/// What an applet may ask of the place it lives in.
abstract interface class AppletContext implements AppletStore {
  /// Opens the applet's own panel, e.g. for a question that cannot wait.
  void openPanel(String applet);

  /// Opens System Settings at [page].
  void openSettings(String page);

  /// Shows a level (volume, brightness) in the middle of the screen.
  void showLevel(Object glyph, double level);

  /// The other applets, for the ones made of others (Control Centre).
  List<Applet> get applets;
}

/// The contract between an applet and everything that shows it.
///
/// Implement it through [AppletBase] unless the applet shares nothing with
/// the others.
abstract interface class Applet implements Listenable {
  /// Stable id, also the key of its preferences.
  String get id;
  String get name;

  /// Its hardware or service is there. Others are not shown in the Pane.
  bool get available;

  /// Why it is not [available], for System Settings.
  String? get unavailableReason;

  /// Switched on or in use; decides [AppletShow.whenActive].
  bool get active;

  AppletShow get show;
  set show(AppletShow value);

  /// Has a tile in Control Centre.
  bool get hasTile;

  /// The tile takes the whole width (a slider).
  bool get wideTile;
  bool get inControlCenter;
  set inControlCenter(bool value);

  /// System Settings page with the applet's own options, if it has any.
  String? get settingsPage;

  /// The item in the Pane.
  Widget buildIcon(BuildContext context, AppletStyle style);

  /// What opens below the item.
  Widget buildPanel(BuildContext context, VoidCallback close);

  /// Its part of Control Centre. [open] goes to the full panel.
  Widget buildTile(BuildContext context, VoidCallback open);

  /// The item was pressed. True: that was all, no panel opens.
  bool onPressed();

  /// The wheel over the item; positive is up.
  void onScroll(double steps);

  /// The panel opened or closed: scanning and the like run in between.
  void onOpened();
  void onClosed();

  void attach(AppletContext context);
  void dispose();
}

/// Behaviour all applets share: preferences, following a service, running an
/// action with its error shown in the panel, and the panel's frame.
abstract class AppletBase extends ChangeNotifier implements Applet {
  AppletBase([List<Listenable> services = const []]) : _services = services {
    for (final s in _services) {
      s.addListener(changed);
    }
  }

  final List<Listenable> _services;
  AppletContext? _context;
  AppletContext get host => _context!;
  bool _open = false;
  bool _disposed = false;
  bool get isOpen => _open;

  @override
  void attach(AppletContext context) {
    _context = context;
    onAttached();
  }

  /// Preferences can be read from here on.
  @protected
  void onAttached() {}

  /// Something to show changed.
  @protected
  void changed() {
    if (!_disposed) notifyListeners();
  }

  // ── preferences ──────────────────────────────────────────────────────────

  T pref<T>(String key, T fallback) {
    final v = _context?.read(id, key);
    if (v is T) return v;
    // JSON has one kind of number.
    if (fallback is double && v is num) return v.toDouble() as T;
    return fallback;
  }

  void setPref(String key, Object? value) {
    if (_context?.read(id, key) == value) return;
    _context?.write(id, key, value);
    changed();
  }

  /// Where it starts out before anyone chose.
  @protected
  AppletShow get defaultShow => AppletShow.always;

  @override
  AppletShow get show => AppletShow.values.asNameMap()[pref<String>('show', '')] ?? defaultShow;
  @override
  set show(AppletShow v) => setPref('show', v.name);

  @override
  bool get hasTile => false;
  @override
  bool get wideTile => false;
  @override
  bool get inControlCenter => hasTile && pref('control_center', true);
  @override
  set inControlCenter(bool v) => setPref('control_center', v);

  // ── defaults ─────────────────────────────────────────────────────────────

  @override
  bool get available => true;
  @override
  String? get unavailableReason => null;
  @override
  bool get active => true;
  @override
  String? get settingsPage => null;
  @override
  Widget buildTile(BuildContext context, VoidCallback open) => const SizedBox.shrink();
  @override
  bool onPressed() => false;
  @override
  void onScroll(double steps) {}

  @override
  @mustCallSuper
  void onOpened() {
    _open = true;
    _error = null;
  }

  @override
  @mustCallSuper
  void onClosed() {
    _open = false;
  }

  // ── actions ──────────────────────────────────────────────────────────────

  String? _error;
  String? get error => _error;
  int _running = 0;
  bool get busy => _running > 0;

  /// Runs [action]; if it fails the panel says why. True when it worked.
  Future<bool> run(Future<void> Function() action) async {
    _running++;
    _error = null;
    changed();
    try {
      await action();
      return true;
    } catch (e) {
      _error = describeError(e);
      debugPrint('[$id] $e');
      return false;
    } finally {
      _running--;
      changed();
    }
  }

  // ── panel ────────────────────────────────────────────────────────────────

  /// The switch at the top of the panel; null = none.
  @protected
  (bool, ValueChanged<bool>)? get mainSwitch => null;

  @protected
  double get panelWidth => 300;

  /// The applet's own part of the panel.
  @protected
  Widget buildContent(BuildContext context, VoidCallback close);

  /// The same two as a page of System Settings.
  (bool, ValueChanged<bool>)? get settingsSwitch => mainSwitch;
  Widget settingsContent(BuildContext context) => buildContent(context, () {});

  @override
  Widget buildPanel(BuildContext context, VoidCallback close) => ListenableBuilder(
        listenable: this,
        builder: (context, _) => PanelFrame(
          title: name,
          width: panelWidth,
          toggle: mainSwitch,
          error: _error,
          settingsLabel: settingsPage == null ? null : '$name Settings…',
          onSettings: () {
            close();
            host.openSettings(settingsPage!);
          },
          child: buildContent(context, close),
        ),
      );

  @override
  @mustCallSuper
  void dispose() {
    _disposed = true;
    for (final s in _services) {
      s.removeListener(changed);
    }
    super.dispose();
  }
}

/// An error in words for a person.
class AppletException implements Exception {
  const AppletException(this.message);
  final String message;
  @override
  String toString() => message;
}

String describeError(Object e) => switch (e) {
      AppletException(:final message) => message,
      DBusAccessDeniedException() || DBusAuthFailedException() => 'You are not allowed to change this.',
      DBusServiceUnknownException() => 'The system service is not running.',
      DBusMethodResponseException(:final errorName, :final response) => switch (errorName) {
          final n when n.endsWith('.NotAuthorized') || n.endsWith('.PermissionDenied') || n.endsWith('.InteractiveAuthorizationRequired') => 'You are not allowed to change this.',
          _ => response.values.isNotEmpty && response.values.first is DBusString ? response.values.first.asString() : errorName.split('.').last,
        },
      TimeoutException() => 'It took too long.',
      _ => 'That did not work.',
    };
