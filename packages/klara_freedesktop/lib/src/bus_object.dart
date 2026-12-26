import 'dart:async';

import 'package:dbus/dbus.dart';
import 'package:flutter/foundation.dart';

/// What a method takes, what it returns, and the method.
class BusMethod {
  const BusMethod(this.input, this.output, this.run);

  final String input;
  final String output;
  final FutureOr<List<DBusValue>> Function(DBusMethodCall call) run;
}

/// Thrown by a [BusMethod]: the caller gets this D-Bus error.
class BusError implements Exception {
  const BusError(this.message, {this.name = 'org.freedesktop.DBus.Error.Failed'});

  final String name;
  final String message;
  @override
  String toString() => message;
}

/// One object with one interface, described once: calls are checked against
/// the description and introspection is made from it.
class BusObject extends DBusObject {
  BusObject(String path, this.interface, {required this.methods, this.properties = const {}, this.signals = const {}}) : super(DBusObjectPath(path));

  final String interface;
  final Map<String, BusMethod> methods;

  /// Read only.
  final Map<String, DBusValue Function()> properties;

  /// Name → signature.
  final Map<String, String> signals;

  /// To everybody, or only to [to].
  Future<void> emit(String signal, List<DBusValue> values, {String? to}) async {
    try {
      await client?.emitSignal(destination: to, path: path, interface: interface, name: signal, values: values);
    } catch (e) {
      debugPrint('[D-Bus] $signal: $e'); // the bus went away
    }
  }

  @override
  List<DBusIntrospectInterface> introspect() {
    List<DBusIntrospectArgument> args(String s, DBusArgumentDirection d) => [for (final t in DBusSignature(s).split()) DBusIntrospectArgument(t, d)];
    return [
      DBusIntrospectInterface(
        interface,
        methods: [
          for (final MapEntry(:key, :value) in methods.entries) DBusIntrospectMethod(key, args: [...args(value.input, DBusArgumentDirection.in_), ...args(value.output, DBusArgumentDirection.out)]),
        ],
        signals: [for (final MapEntry(:key, :value) in signals.entries) DBusIntrospectSignal(key, args: args(value, DBusArgumentDirection.out))],
        properties: [for (final MapEntry(:key, :value) in properties.entries) DBusIntrospectProperty(key, value().signature, access: DBusPropertyAccess.read)],
      ),
    ];
  }

  @override
  Future<DBusMethodResponse> handleMethodCall(DBusMethodCall call) async {
    if (call.interface != null && call.interface != interface) return DBusMethodErrorResponse.unknownInterface();
    final m = methods[call.name];
    if (m == null) return DBusMethodErrorResponse.unknownMethod();
    if (call.signature.value != m.input) return DBusMethodErrorResponse.invalidArgs('${call.name} takes (${m.input})');
    try {
      return DBusMethodSuccessResponse(await m.run(call));
    } on BusError catch (e) {
      return DBusMethodErrorResponse(e.name, [DBusString(e.message)]);
    } catch (e, s) {
      // A caller must never hang, whatever it sent.
      debugPrint('[D-Bus] ${call.name}: $e\n$s');
      return DBusMethodErrorResponse.failed('${call.name} failed');
    }
  }

  @override
  Future<DBusMethodResponse> getProperty(String interface, String name) async {
    final p = interface == this.interface ? properties[name] : null;
    return p == null ? DBusMethodErrorResponse.unknownProperty() : DBusGetPropertyResponse(p());
  }

  @override
  Future<DBusMethodResponse> setProperty(String interface, String name, DBusValue value) async =>
      interface == this.interface && properties.containsKey(name) ? DBusMethodErrorResponse.propertyReadOnly() : DBusMethodErrorResponse.unknownProperty();

  @override
  Future<DBusMethodResponse> getAllProperties(String interface) async =>
      DBusGetAllPropertiesResponse({if (interface == this.interface) for (final e in properties.entries) e.key: e.value()});
}

/// Reading what other programs send: wrong types count as missing.
extension LooseValue on DBusValue? {
  String? get string => switch (this) { final DBusString s => s.value, _ => null };
  bool? get boolean => switch (this) { DBusBoolean(:final value) => value, _ => null };
  int? get integer => switch (this) {
        DBusByte(:final value) => value,
        DBusInt16(:final value) => value,
        DBusUint16(:final value) => value,
        DBusInt32(:final value) => value,
        DBusUint32(:final value) => value,
        DBusInt64(:final value) => value,
        DBusUint64(:final value) => value,
        _ => null,
      };
}
