enum RelayDisplayState {
  on,
  off,
  unknown,
  pending,
  error;

  String get badgeLabel {
    switch (this) {
      case RelayDisplayState.on:
        return 'ON';
      case RelayDisplayState.off:
        return 'OFF';
      case RelayDisplayState.unknown:
        return 'UNKNOWN';
      case RelayDisplayState.pending:
        return 'PENDING';
      case RelayDisplayState.error:
        return 'ERROR';
    }
  }
}

enum RelayRouteKind {
  canonical,
  legacyAdapter;

  static RelayRouteKind fromString(String? raw) {
    switch (raw?.trim()) {
      case 'legacy_adapter':
        return RelayRouteKind.legacyAdapter;
      default:
        return RelayRouteKind.canonical;
    }
  }

  String get wireValue {
    switch (this) {
      case RelayRouteKind.canonical:
        return 'canonical';
      case RelayRouteKind.legacyAdapter:
        return 'legacy_adapter';
    }
  }
}

enum RelayCommandOrigin {
  app,
  voice,
  syncReplay;

  static RelayCommandOrigin fromString(String? raw) {
    switch (raw?.trim().toUpperCase()) {
      case 'SYNC_REPLAY':
        return RelayCommandOrigin.syncReplay;
      case 'VOICE':
        return RelayCommandOrigin.voice;
      default:
        return RelayCommandOrigin.app;
    }
  }

  String get wireValue {
    switch (this) {
      case RelayCommandOrigin.app:
        return 'APP';
      case RelayCommandOrigin.voice:
        return 'VOICE';
      case RelayCommandOrigin.syncReplay:
        return 'SYNC_REPLAY';
    }
  }
}

enum RelayRoutingErrorCode {
  unauthenticated,
  deviceNotRegistered,
  unauthorizedHousehold,
  deviceUnavailable,
  invalidMetadata,
  invalidGang,
  relayUnsupported,
  invalidLegacyRoute,
  commandInFlight,
  offlineQueued,
  networkError,
}

class RelayRoutingException implements Exception {
  const RelayRoutingException(this.code, this.message);

  final RelayRoutingErrorCode code;
  final String message;

  bool get isPermanentValidationError {
    switch (code) {
      case RelayRoutingErrorCode.unauthenticated:
      case RelayRoutingErrorCode.deviceNotRegistered:
      case RelayRoutingErrorCode.unauthorizedHousehold:
      case RelayRoutingErrorCode.deviceUnavailable:
      case RelayRoutingErrorCode.invalidMetadata:
      case RelayRoutingErrorCode.invalidGang:
      case RelayRoutingErrorCode.relayUnsupported:
      case RelayRoutingErrorCode.invalidLegacyRoute:
        return true;
      case RelayRoutingErrorCode.commandInFlight:
      case RelayRoutingErrorCode.offlineQueued:
      case RelayRoutingErrorCode.networkError:
        return false;
    }
  }

  @override
  String toString() => 'RelayRoutingException(${code.name}): $message';
}

/// Validated, route-resolved relay command record used for both immediate
/// dispatch and offline `sync_queue` persistence.
class RelayCommand {
  const RelayCommand({
    required this.commandId,
    required this.householdId,
    required this.deviceId,
    required this.gangId,
    required this.desiredState,
    required this.routeKind,
    required this.resolvedPath,
    required this.commandSource,
    required this.timestampMs,
  });

  final String commandId;
  final String householdId;
  final String deviceId;
  final String gangId;
  final bool desiredState;
  final RelayRouteKind routeKind;
  final String resolvedPath;
  final RelayCommandOrigin commandSource;
  final int timestampMs;

  String get commandLabel => desiredState ? 'ON' : 'OFF';
  bool get isLegacyRoute => routeKind == RelayRouteKind.legacyAdapter;

  Map<String, dynamic> toMap() => <String, dynamic>{
    'commandId': commandId,
    'householdId': householdId,
    'deviceId': deviceId,
    'gangId': gangId,
    'desiredState': desiredState,
    'command': commandLabel,
    'routeKind': routeKind.wireValue,
    'resolvedPath': resolvedPath,
    'commandSource': commandSource.wireValue,
    'timestampMs': timestampMs,
  };

  factory RelayCommand.fromMap(Map<dynamic, dynamic> map) {
    final desired = map['desiredState'] is bool
        ? map['desiredState'] == true
        : map['command']?.toString().toUpperCase() == 'ON';
    return RelayCommand(
      commandId: (map['commandId'] ?? '').toString(),
      householdId: (map['householdId'] ?? '').toString(),
      deviceId: (map['deviceId'] ?? '').toString(),
      gangId: (map['gangId'] ?? '').toString(),
      desiredState: desired,
      routeKind: RelayRouteKind.fromString(map['routeKind']?.toString()),
      resolvedPath: (map['resolvedPath'] ?? '').toString(),
      commandSource: RelayCommandOrigin.fromString(
        map['commandSource']?.toString(),
      ),
      timestampMs: ((map['timestampMs'] ?? 0) as num).toInt(),
    );
  }

  RelayCommand copyWith({
    RelayCommandOrigin? commandSource,
    String? resolvedPath,
    RelayRouteKind? routeKind,
  }) {
    return RelayCommand(
      commandId: commandId,
      householdId: householdId,
      deviceId: deviceId,
      gangId: gangId,
      desiredState: desiredState,
      routeKind: routeKind ?? this.routeKind,
      resolvedPath: resolvedPath ?? this.resolvedPath,
      commandSource: commandSource ?? this.commandSource,
      timestampMs: timestampMs,
    );
  }
}

/// UI-facing execution & hardware state snapshot for a single physical gang.
class GangControlSnapshot {
  const GangControlSnapshot({
    required this.deviceId,
    required this.gangId,
    this.requestedState,
    this.confirmedState,
    required this.displayState,
    this.isInFlight = false,
    this.isQueuedOffline = false,
    this.isLegacyRoute = false,
    this.hasHardwareFeedback = false,
    this.lastError,
    this.lastUpdatedAt,
  });

  final String deviceId;
  final String gangId;
  final bool? requestedState;
  final bool? confirmedState;
  final RelayDisplayState displayState;
  final bool isInFlight;
  final bool isQueuedOffline;
  final bool isLegacyRoute;
  final bool hasHardwareFeedback;
  final String? lastError;
  final int? lastUpdatedAt;

  /// Effective boolean shown by the interactive toggle switch while preserving
  /// safe fallback to confirmed state after an execution error.
  bool get effectiveToggleValue {
    if (isInFlight || isQueuedOffline) {
      return requestedState ?? confirmedState ?? false;
    }
    if (displayState == RelayDisplayState.error) {
      return confirmedState ?? requestedState ?? false;
    }
    return confirmedState ?? requestedState ?? false;
  }

  String get stateCaption {
    if (isInFlight) {
      return 'Sending ${requestedState == true ? 'ON' : 'OFF'}...';
    }
    if (isQueuedOffline) {
      return 'Queued offline (${requestedState == true ? 'ON' : 'OFF'}) · Syncs on reconnect';
    }
    if (displayState == RelayDisplayState.error) {
      return lastError ?? 'Command failed';
    }
    if (displayState == RelayDisplayState.pending) {
      return 'Requested ${requestedState == true ? 'ON' : 'OFF'} · Awaiting device confirmation';
    }
    if (displayState == RelayDisplayState.unknown) {
      return 'Relay state unknown';
    }
    if (isLegacyRoute || !hasHardwareFeedback) {
      return 'Requested ${effectiveToggleValue ? 'ON' : 'OFF'} (legacy/unconfirmed)';
    }
    return 'Confirmed ${confirmedState == true ? 'ON' : 'OFF'} by hardware';
  }
}
