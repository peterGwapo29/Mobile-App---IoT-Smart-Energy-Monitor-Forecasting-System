import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';

/// Tracks network interface connectivity and Firebase RTDB reachability.
class ConnectivityService {
  ConnectivityService({
    Connectivity? connectivity,
    Future<List<ConnectivityResult>> Function()? checkConnectivityOverride,
    Stream<List<ConnectivityResult>>? onConnectivityChangedOverride,
  }) : _connectivity = connectivity ?? Connectivity(),
       _checkConnectivityOverride = checkConnectivityOverride,
       _onConnectivityChangedOverride = onConnectivityChangedOverride;

  final Connectivity _connectivity;
  final Future<List<ConnectivityResult>> Function()? _checkConnectivityOverride;
  final Stream<List<ConnectivityResult>>? _onConnectivityChangedOverride;

  final StreamController<bool> _networkChanges =
      StreamController<bool>.broadcast();
  StreamSubscription<List<ConnectivityResult>>? _sub;

  bool _started = false;
  bool _isNetworkOnline = true;
  bool _isFirebaseReachable = true;
  String? _lastReachabilityError;

  bool get isNetworkOnline => _isNetworkOnline;
  bool get isFirebaseReachable => _isNetworkOnline && _isFirebaseReachable;
  String? get lastReachabilityError => _lastReachabilityError;

  /// Broadcasts `true` / `false` whenever the network online state changes.
  Stream<bool> get networkChanges => _networkChanges.stream;

  Future<void> start() async {
    if (_started) return;
    _started = true;

    try {
      final results = _checkConnectivityOverride != null
          ? await _checkConnectivityOverride()
          : await _connectivity.checkConnectivity();
      _applyResults(results, emitIfChanged: false);
    } catch (e) {
      debugPrint('Connectivity check unavailable: $e');
    }

    try {
      final sourceStream =
          _onConnectivityChangedOverride ?? _connectivity.onConnectivityChanged;
      _sub = sourceStream.listen(
        (results) => _applyResults(results, emitIfChanged: true),
        onError: (Object error) {
          debugPrint('Connectivity stream error: $error');
        },
      );
    } catch (e) {
      debugPrint('Connectivity stream unavailable: $e');
    }
  }

  void _applyResults(
    List<ConnectivityResult> results, {
    required bool emitIfChanged,
  }) {
    final online = results.any((r) => r != ConnectivityResult.none);
    final changed = online != _isNetworkOnline;
    _isNetworkOnline = online;
    if (online) {
      // Reset reachability optimistically on interface recovery; verified by
      // subsequent Firebase operations.
      _isFirebaseReachable = true;
      _lastReachabilityError = null;
    } else {
      _isFirebaseReachable = false;
    }
    if (changed && emitIfChanged && !_networkChanges.isClosed) {
      _networkChanges.add(online);
    }
  }

  void reportFirebaseSuccess() {
    _isFirebaseReachable = true;
    _lastReachabilityError = null;
  }

  void reportFirebaseFailure(String error) {
    _isFirebaseReachable = false;
    _lastReachabilityError = error;
  }

  void dispose() {
    _sub?.cancel();
    _sub = null;
    if (!_networkChanges.isClosed) {
      _networkChanges.close();
    }
  }
}
