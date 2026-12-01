import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_database/firebase_database.dart';

import '../models/relay_command_model.dart';

/// Routes gang relay commands to either a backward-compatible legacy RTDB path
/// (e.g. `switches/switch_gang_1/relayCmd`) or the canonical runtime path
/// (`device_runtime/{deviceId}/gangs/{gangId}/relayCmd`).
///
/// This preserves existing ESP32 switch firmware without downtime while
/// enabling dynamic multi-gang control for QR-registered devices.
class RelayControlService {
  RelayControlService({
    required this.firebaseEnabled,
    Future<void> Function(String path, bool state)? setRelayOverride,
    Stream<bool> Function(String path)? watchRelayOverride,
  }) : _setRelayOverride = setRelayOverride,
       _watchRelayOverride = watchRelayOverride;

  final bool firebaseEnabled;
  final Future<void> Function(String path, bool state)? _setRelayOverride;
  final Stream<bool> Function(String path)? _watchRelayOverride;
  FirebaseDatabase get _db => FirebaseDatabase.instance;

  final Map<String, bool> _demoStates = <String, bool>{};
  final Map<String, StreamController<bool>> _demoControllers =
      <String, StreamController<bool>>{};

  bool? getDemoState(String path) => _demoStates[path];

  /// Resolves the exact RTDB command path for a gang.
  static String resolveRelayCommandPath({
    required String deviceId,
    required String gangId,
    String? legacyRelayPath,
  }) {
    final legacy = legacyRelayPath?.trim() ?? '';
    if (legacy.isNotEmpty) {
      return legacy.startsWith('/') ? legacy.substring(1) : legacy;
    }
    return 'device_runtime/$deviceId/gangs/$gangId/relayCmd';
  }

  /// Sends a validated [RelayCommand] to its resolved RTDB path with a bounded
  /// network timeout and structured error mapping.
  Future<void> executeCommand(
    RelayCommand command, {
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final path = command.resolvedPath;
    if (_setRelayOverride != null) {
      try {
        await _setRelayOverride(path, command.desiredState).timeout(timeout);
        _demoStates[path] = command.desiredState;
        _controllerFor(path).add(command.desiredState);
        return;
      } on RelayRoutingException {
        rethrow;
      } on TimeoutException {
        throw const RelayRoutingException(
          RelayRoutingErrorCode.networkError,
          'Relay command timed out. Check connection and try again.',
        );
      } catch (e) {
        throw _mapWriteError(e);
      }
    }

    if (!firebaseEnabled) {
      _demoStates[path] = command.desiredState;
      _controllerFor(path).add(command.desiredState);
      return;
    }

    try {
      await _db.ref(path).set(command.desiredState).timeout(timeout);
    } on TimeoutException {
      throw const RelayRoutingException(
        RelayRoutingErrorCode.networkError,
        'Relay command timed out. Check connection and try again.',
      );
    } catch (e) {
      throw _mapWriteError(e);
    }
  }

  RelayRoutingException _mapWriteError(Object error) {
    if (error is RelayRoutingException) return error;
    final msg = error.toString().toLowerCase();
    if (msg.contains('permission-denied') ||
        msg.contains('permission_denied') ||
        msg.contains('unauthorized') ||
        (error is FirebaseException &&
            error.code.toLowerCase() == 'permission-denied')) {
      return const RelayRoutingException(
        RelayRoutingErrorCode.unauthorizedHousehold,
        'Relay command denied by Firebase security rules.',
      );
    }
    return RelayRoutingException(
      RelayRoutingErrorCode.networkError,
      'Failed to send relay command: $error',
    );
  }

  /// Sends a boolean ON/OFF relay command for a specific gang.
  Future<void> setGangRelay({
    required String deviceId,
    required String gangId,
    required bool state,
    String? legacyRelayPath,
  }) async {
    final path = resolveRelayCommandPath(
      deviceId: deviceId,
      gangId: gangId,
      legacyRelayPath: legacyRelayPath,
    );

    if (_setRelayOverride != null) {
      await _setRelayOverride(path, state);
      _demoStates[path] = state;
      _controllerFor(path).add(state);
      return;
    }

    if (!firebaseEnabled) {
      _demoStates[path] = state;
      _controllerFor(path).add(state);
      return;
    }

    await _db.ref(path).set(state);
  }

  /// Watches the command value at the resolved relay path.
  ///
  /// For legacy paths (`switches/switch_gang_X/relayCmd`), this mirrors the
  /// exact behavior of the existing `DevicesScreen`. For canonical devices,
  /// callers can also observe `GangRuntime.relayState` for hardware feedback.
  Stream<bool> watchGangRelayCommand({
    required String deviceId,
    required String gangId,
    String? legacyRelayPath,
  }) {
    final path = resolveRelayCommandPath(
      deviceId: deviceId,
      gangId: gangId,
      legacyRelayPath: legacyRelayPath,
    );

    if (_watchRelayOverride != null) {
      return _watchRelayOverride(path);
    }

    if (!firebaseEnabled) {
      final controller = _controllerFor(path);
      return _startWith(controller.stream, () => _demoStates[path] ?? false);
    }

    return _db.ref(path).onValue.map((event) => event.snapshot.value == true);
  }

  StreamController<bool> _controllerFor(String path) {
    return _demoControllers.putIfAbsent(
      path,
      () => StreamController<bool>.broadcast(),
    );
  }

  Stream<T> _startWith<T>(Stream<T> source, T Function() initial) {
    late StreamController<T> out;
    StreamSubscription<T>? sub;
    out = StreamController<T>(
      onListen: () {
        sub = source.listen(out.add, onError: out.addError, onDone: out.close);
        out.add(initial());
      },
      onCancel: () => sub?.cancel(),
    );
    return out.stream;
  }

  void dispose() {
    for (final c in _demoControllers.values) {
      c.close();
    }
    _demoControllers.clear();
  }
}
