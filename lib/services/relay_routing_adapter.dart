import '../models/household_device_model.dart';
import '../models/physical_device_model.dart';
import '../models/relay_command_model.dart';
import 'device_capability_resolver.dart';

/// Validates household ownership, physical gang metadata, and hardware route
/// resolution before any relay command is dispatched or queued.
class RelayRoutingAdapter {
  const RelayRoutingAdapter._();

  /// Explicit allowlist of legacy ESP32 switch firmware RTDB paths preserved
  /// during migration. Arbitrary paths are rejected, and canonical devices are
  /// never silently mapped here.
  static const Set<String> allowedLegacyPaths = <String>{
    'switches/switch_gang_1/relayCmd',
    'switches/switch_gang_2/relayCmd',
  };

  static String? normalizeLegacyPath(String? raw) {
    final trimmed = raw?.trim() ?? '';
    if (trimmed.isEmpty) return null;
    return trimmed.startsWith('/') ? trimmed.substring(1) : trimmed;
  }

  static bool isAllowedLegacyPath(String? raw) {
    final normalized = normalizeLegacyPath(raw);
    return normalized != null && allowedLegacyPaths.contains(normalized);
  }

  static RelayCommand resolveAndValidateCommand({
    required String householdId,
    required RegisteredDeviceView? view,
    required String gangId,
    required bool desiredState,
    String? legacyPathOverride,
    RelayCommandOrigin origin = RelayCommandOrigin.app,
    int? timestampMs,
    String? commandId,
  }) {
    final cleanHouseId = householdId.trim();
    if (cleanHouseId.isEmpty) {
      throw const RelayRoutingException(
        RelayRoutingErrorCode.unauthenticated,
        'You must be signed in to control a device.',
      );
    }

    if (view == null) {
      throw const RelayRoutingException(
        RelayRoutingErrorCode.deviceNotRegistered,
        'This device is not registered to your household.',
      );
    }

    final physical = view.physical;
    if (physical == null) {
      throw const RelayRoutingException(
        RelayRoutingErrorCode.invalidMetadata,
        'Trusted hardware metadata is unavailable for this device.',
      );
    }

    if (physical.claimStatus != DeviceClaimStatus.claimed) {
      throw const RelayRoutingException(
        RelayRoutingErrorCode.deviceUnavailable,
        'Device is currently disabled, revoked, or unclaimed.',
      );
    }

    final ownerHouseId = physical.ownerHouseId?.trim();
    if (ownerHouseId == null || ownerHouseId != cleanHouseId) {
      throw const RelayRoutingException(
        RelayRoutingErrorCode.unauthorizedHousehold,
        'You do not have permission to control a device owned by another household.',
      );
    }

    if (!physical.hasValidMetadata) {
      throw const RelayRoutingException(
        RelayRoutingErrorCode.invalidMetadata,
        'Device gang configuration is invalid or incomplete.',
      );
    }

    final cleanGangId = gangId.trim();
    final spec = physical.gangSpecs[cleanGangId];
    if (spec == null) {
      throw RelayRoutingException(
        RelayRoutingErrorCode.invalidGang,
        'Physical gang $cleanGangId does not exist on ${view.displayName}.',
      );
    }

    if (!DeviceCapabilityResolver.supportsRelayControl(
      physical.deviceType,
      gangHasRelay: spec.hasRelay,
    )) {
      throw RelayRoutingException(
        RelayRoutingErrorCode.relayUnsupported,
        physical.deviceType == ScaleDeviceType.socket
            ? 'Monitoring sockets do not support relay control.'
            : 'Gang ${spec.gangNumber} does not support relay control.',
      );
    }

    final candidateLegacy = normalizeLegacyPath(
      legacyPathOverride ?? view.assignment.gangs[cleanGangId]?.legacyRelayPath,
    );

    final RelayRouteKind routeKind;
    final String resolvedPath;
    if (candidateLegacy != null) {
      if (!allowedLegacyPaths.contains(candidateLegacy)) {
        throw RelayRoutingException(
          RelayRoutingErrorCode.invalidLegacyRoute,
          'Unsupported legacy relay path: $candidateLegacy',
        );
      }
      routeKind = RelayRouteKind.legacyAdapter;
      resolvedPath = candidateLegacy;
    } else {
      routeKind = RelayRouteKind.canonical;
      resolvedPath =
          'device_runtime/${view.deviceId}/gangs/$cleanGangId/relayCmd';
    }

    final nowMs = timestampMs ?? DateTime.now().millisecondsSinceEpoch;
    final id = (commandId != null && commandId.trim().isNotEmpty)
        ? commandId.trim()
        : 'cmd_${view.deviceId}_${cleanGangId}_$nowMs';

    return RelayCommand(
      commandId: id,
      householdId: cleanHouseId,
      deviceId: view.deviceId,
      gangId: cleanGangId,
      desiredState: desiredState,
      routeKind: routeKind,
      resolvedPath: resolvedPath,
      commandSource: origin,
      timestampMs: nowMs,
    );
  }
}
