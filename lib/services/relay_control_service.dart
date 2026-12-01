import 'dart:async';

import 'package:firebase_database/firebase_database.dart';

/// Routes gang relay commands to either a backward-compatible legacy RTDB path
/// (e.g. `switches/switch_gang_1/relayCmd`) or the canonical runtime path
/// (`device_runtime/{deviceId}/gangs/{gangId}/relayCmd`).
///
/// This preserves existing ESP32 switch firmware without downtime while
/// enabling dynamic multi-gang control for QR-registered devices.
class RelayControlService {
  RelayControlService({required this.firebaseEnabled});

  final bool firebaseEnabled;
  FirebaseDatabase get _db => FirebaseDatabase.instance;

  final Map<String, bool> _demoStates = <String, bool>{};
  final Map<String, StreamController<bool>> _demoControllers =
      <String, StreamController<bool>>{};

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
        sub = source.listen(
          out.add,
          onError: out.addError,
          onDone: out.close,
        );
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
