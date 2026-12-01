import '../models/device_capabilities_model.dart';
import '../models/gang_model.dart';
import '../models/physical_device_model.dart';

/// Authoritative resolver for ScaleVision hardware capabilities and gang specs.
///
/// Centralizes capability derivation so Admin provisioning, Firebase RTDB
/// persistence, SQLite caching, household registration, UI display, and
/// relay command routing all enforce the exact same rules:
/// - `Socket` never receives relay control (even on legacy/edited records).
/// - `Switch` automatically enables relay control.
/// - Both `Socket` and `Switch` automatically enable electricity monitoring.
class DeviceCapabilityResolver {
  const DeviceCapabilityResolver._();

  static const DeviceCapabilities _socketCapabilities = DeviceCapabilities(
    relayControl: false,
    electricityMonitoring: true,
    voltageMonitoring: true,
    currentMonitoring: true,
    activePowerMonitoring: true,
    energyMonitoring: true,
    powerFactorMonitoring: true,
    frequencyMonitoring: true,
  );

  static const DeviceCapabilities _switchCapabilities = DeviceCapabilities(
    relayControl: true,
    electricityMonitoring: true,
    voltageMonitoring: true,
    currentMonitoring: true,
    activePowerMonitoring: true,
    energyMonitoring: true,
    powerFactorMonitoring: true,
    frequencyMonitoring: true,
  );

  static DeviceCapabilities resolveCapabilities(ScaleDeviceType deviceType) {
    switch (deviceType) {
      case ScaleDeviceType.socket:
        return _socketCapabilities;
      case ScaleDeviceType.switchDevice:
        return _switchCapabilities;
      case ScaleDeviceType.hybrid:
      case ScaleDeviceType.unknown:
        return _socketCapabilities;
    }
  }

  static bool supportsRelayControl(
    ScaleDeviceType deviceType, {
    bool? gangHasRelay,
  }) {
    switch (deviceType) {
      case ScaleDeviceType.socket:
        return false;
      case ScaleDeviceType.switchDevice:
        return gangHasRelay ?? true;
      case ScaleDeviceType.hybrid:
      case ScaleDeviceType.unknown:
        return gangHasRelay == true;
    }
  }

  static bool supportsEnergyMonitoring(
    ScaleDeviceType deviceType, {
    bool? gangHasMonitoring,
  }) {
    switch (deviceType) {
      case ScaleDeviceType.socket:
      case ScaleDeviceType.switchDevice:
        return true;
      case ScaleDeviceType.hybrid:
      case ScaleDeviceType.unknown:
        return gangHasMonitoring == true;
    }
  }

  static bool supportsVoiceCommands(
    ScaleDeviceType deviceType, {
    bool enabled = true,
  }) {
    return deviceType == ScaleDeviceType.switchDevice && enabled;
  }

  static String defaultHardwareModel(
    ScaleDeviceType deviceType,
    int gangCount,
  ) {
    return deviceType == ScaleDeviceType.socket
        ? 'ScaleVision ${gangCount}G Socket'
        : 'ScaleVision ${gangCount}G Switch';
  }

  static Map<String, GangSpec> normalizeGangSpecs({
    required ScaleDeviceType deviceType,
    required Map<String, GangSpec> gangSpecs,
  }) {
    final relayAllowed = supportsRelayControl(deviceType);
    final out = <String, GangSpec>{};

    for (final entry in gangSpecs.entries) {
      final spec = entry.value;
      final trimmedName = spec.gangName?.trim();
      final effectiveName = (trimmedName != null && trimmedName.isNotEmpty)
          ? trimmedName
          : 'Gang ${spec.gangNumber}';
      final effectiveSensorType = spec.sensorType == GangSensorType.none
          ? GangSensorType.pzem004t
          : spec.sensorType;
      final trimmedModel = spec.monitoringModel?.trim();
      final effectiveModel = (trimmedModel != null && trimmedModel.isNotEmpty)
          ? trimmedModel
          : 'PZEM-004T';
      final trimmedSensorUid = spec.monitoringSerialNumber?.trim();
      final effectiveSensorUid =
          (trimmedSensorUid != null && trimmedSensorUid.isNotEmpty)
          ? trimmedSensorUid
          : null;
      final trimmedChannel = spec.sensorChannel?.trim();
      final effectiveChannel =
          (trimmedChannel != null && trimmedChannel.isNotEmpty)
          ? trimmedChannel
          : (effectiveSensorUid != null
                ? effectiveSensorUid.toUpperCase().replaceAll(
                    RegExp(r'[^A-Z0-9_-]'),
                    '_',
                  )
                : '${effectiveSensorType.wireValue}_${spec.gangNumber}');

      out[entry.key] = GangSpec(
        gangId: spec.gangId,
        gangNumber: spec.gangNumber,
        hasRelay: relayAllowed,
        hasMonitoring: true,
        sensorType: effectiveSensorType,
        sensorChannel: effectiveChannel,
        gangName: effectiveName,
        monitoringModel: effectiveModel,
        monitoringSerialNumber: effectiveSensorUid,
        communicationProtocol: spec.communicationProtocol,
        ctRatedCurrent: spec.ctRatedCurrent,
      );
    }
    return out;
  }
}
