import '../constants/billing.dart';

enum GangSensorType {
  none,
  pzem004t,
  ctClamp,
  unknown;

  static GangSensorType fromString(String? raw) {
    switch (raw?.trim().toLowerCase()) {
      case 'none':
      case '':
      case null:
        return GangSensorType.none;
      case 'pzem004t':
      case 'pzem':
        return GangSensorType.pzem004t;
      case 'ct_clamp':
      case 'ctclamp':
      case 'ct':
        return GangSensorType.ctClamp;
      default:
        return GangSensorType.unknown;
    }
  }

  String get wireValue {
    switch (this) {
      case GangSensorType.none:
        return 'none';
      case GangSensorType.pzem004t:
        return 'pzem004t';
      case GangSensorType.ctClamp:
        return 'ct_clamp';
      case GangSensorType.unknown:
        return 'unknown';
    }
  }
}

/// Factory/hardware specification of a single physical gang from
/// `/device_registry/{deviceId}/gangSpecs/{gangId}`.
class GangSpec {
  const GangSpec({
    required this.gangId,
    required this.gangNumber,
    required this.hasRelay,
    required this.hasMonitoring,
    this.sensorType = GangSensorType.none,
    this.sensorChannel,
    this.gangName,
    this.monitoringModel,
    this.monitoringSerialNumber,
    this.communicationProtocol,
    this.ctRatedCurrent,
  });

  final String gangId;
  final int gangNumber;
  final bool hasRelay;
  final bool hasMonitoring;
  final GangSensorType sensorType;
  final String? sensorChannel;
  final String? gangName;
  final String? monitoringModel;
  final String? monitoringSerialNumber;
  final String? communicationProtocol;
  final double? ctRatedCurrent;

  factory GangSpec.fromMap(String gangId, Map<dynamic, dynamic> map) {
    final ctRaw = map['ctRatedCurrent'];
    String? optStr(String key) {
      final raw = map[key]?.toString().trim();
      return (raw == null || raw.isEmpty) ? null : raw;
    }

    return GangSpec(
      gangId: gangId,
      gangNumber: ((map['gangNumber'] ?? 0) as num).toInt(),
      hasRelay: map['hasRelay'] == true,
      hasMonitoring: map['hasMonitoring'] == true,
      sensorType: GangSensorType.fromString(map['sensorType']?.toString()),
      sensorChannel: optStr('sensorChannel'),
      gangName: optStr('gangName'),
      monitoringModel: optStr('monitoringModel'),
      monitoringSerialNumber: optStr('monitoringSerialNumber'),
      communicationProtocol: optStr('communicationProtocol'),
      ctRatedCurrent: ctRaw is num
          ? ctRaw.toDouble()
          : double.tryParse(ctRaw?.toString() ?? ''),
    );
  }

  Map<String, dynamic> toMap() => <String, dynamic>{
    'gangNumber': gangNumber,
    'hasRelay': hasRelay,
    'hasMonitoring': hasMonitoring,
    'sensorType': sensorType.wireValue,
    if (sensorChannel != null && sensorChannel!.isNotEmpty)
      'sensorChannel': sensorChannel,
    if (gangName != null && gangName!.isNotEmpty) 'gangName': gangName,
    if (monitoringModel != null && monitoringModel!.isNotEmpty)
      'monitoringModel': monitoringModel,
    if (monitoringSerialNumber != null && monitoringSerialNumber!.isNotEmpty)
      'monitoringSerialNumber': monitoringSerialNumber,
    if (communicationProtocol != null && communicationProtocol!.isNotEmpty)
      'communicationProtocol': communicationProtocol,
    if (ctRatedCurrent != null) 'ctRatedCurrent': ctRatedCurrent,
  };

  GangSpec copyWith({
    int? gangNumber,
    bool? hasRelay,
    bool? hasMonitoring,
    GangSensorType? sensorType,
    String? sensorChannel,
    String? gangName,
    String? monitoringModel,
    String? monitoringSerialNumber,
    String? communicationProtocol,
    double? ctRatedCurrent,
  }) {
    return GangSpec(
      gangId: gangId,
      gangNumber: gangNumber ?? this.gangNumber,
      hasRelay: hasRelay ?? this.hasRelay,
      hasMonitoring: hasMonitoring ?? this.hasMonitoring,
      sensorType: sensorType ?? this.sensorType,
      sensorChannel: sensorChannel ?? this.sensorChannel,
      gangName: gangName ?? this.gangName,
      monitoringModel: monitoringModel ?? this.monitoringModel,
      monitoringSerialNumber:
          monitoringSerialNumber ?? this.monitoringSerialNumber,
      communicationProtocol:
          communicationProtocol ?? this.communicationProtocol,
      ctRatedCurrent: ctRatedCurrent ?? this.ctRatedCurrent,
    );
  }
}

/// Household-owned configuration for a single gang from
/// `/households/{houseId}/devices/{deviceId}/gangs/{gangId}`.
class GangConfig {
  const GangConfig({
    required this.gangId,
    required this.customName,
    this.roomLabel,
    this.applianceType,
    this.legacyRelayPath,
    this.alertThresholdWatts,
    this.isHidden = false,
    this.sortOrder,
  });

  final String gangId;
  final String customName;
  final String? roomLabel;
  final String? applianceType;

  /// Optional backward-compatibility RTDB path (e.g. `switches/switch_gang_1/relayCmd`)
  /// used by existing ESP32 switch firmware during gradual migration.
  final String? legacyRelayPath;
  final double? alertThresholdWatts;
  final bool isHidden;
  final int? sortOrder;

  factory GangConfig.fromMap(String gangId, Map<dynamic, dynamic> map) {
    final thresholdRaw = map['alertThresholdWatts'];
    final sortRaw = map['sortOrder'];
    return GangConfig(
      gangId: gangId,
      customName: (map['customName'] ?? gangId).toString(),
      roomLabel: map['roomLabel']?.toString(),
      applianceType: map['applianceType']?.toString(),
      legacyRelayPath: map['legacyRelayPath']?.toString(),
      alertThresholdWatts: thresholdRaw is num ? thresholdRaw.toDouble() : null,
      isHidden: map['isHidden'] == true,
      sortOrder: sortRaw is num ? sortRaw.toInt() : null,
    );
  }

  Map<String, dynamic> toMap() => <String, dynamic>{
    'customName': customName,
    if (roomLabel != null && roomLabel!.isNotEmpty) 'roomLabel': roomLabel,
    if (applianceType != null && applianceType!.isNotEmpty)
      'applianceType': applianceType,
    if (legacyRelayPath != null && legacyRelayPath!.isNotEmpty)
      'legacyRelayPath': legacyRelayPath,
    if (alertThresholdWatts != null) 'alertThresholdWatts': alertThresholdWatts,
    if (isHidden) 'isHidden': isHidden,
    if (sortOrder != null) 'sortOrder': sortOrder,
  };

  GangConfig copyWith({
    String? customName,
    String? roomLabel,
    String? applianceType,
    String? legacyRelayPath,
    double? alertThresholdWatts,
    bool? isHidden,
    int? sortOrder,
  }) {
    return GangConfig(
      gangId: gangId,
      customName: customName ?? this.customName,
      roomLabel: roomLabel ?? this.roomLabel,
      applianceType: applianceType ?? this.applianceType,
      legacyRelayPath: legacyRelayPath ?? this.legacyRelayPath,
      alertThresholdWatts: alertThresholdWatts ?? this.alertThresholdWatts,
      isHidden: isHidden ?? this.isHidden,
      sortOrder: sortOrder ?? this.sortOrder,
    );
  }
}

/// Live electrical telemetry for a single gang from
/// `/device_runtime/{deviceId}/gangs/{gangId}/telemetry`.
class GangTelemetry {
  const GangTelemetry({
    this.voltage = 0.0,
    this.current = 0.0,
    this.powerWatts = 0.0,
    this.energyKwh = 0.0,
    this.powerFactor,
    this.frequency,
    this.timestamp = 0,
  });

  final double voltage;
  final double current;
  final double powerWatts;
  final double energyKwh;
  final double? powerFactor;
  final double? frequency;
  final int timestamp;

  bool get isIdle => current < kIdleCurrentThresholdAmps;
  String get statusLabel => isIdle ? 'Idle' : 'Running';
  double get estimatedCostPhp => energyKwh * kElectricityRatePhpPerKwh;

  factory GangTelemetry.fromMap(Map<dynamic, dynamic>? map) {
    if (map == null) return const GangTelemetry();
    double readNum(List<String> keys) {
      for (final k in keys) {
        final v = map[k];
        if (v is num) return v.toDouble();
        if (v != null) {
          final parsed = double.tryParse(v.toString());
          if (parsed != null) return parsed;
        }
      }
      return 0.0;
    }

    double? readOptNum(List<String> keys) {
      for (final k in keys) {
        final v = map[k];
        if (v is num) return v.toDouble();
        if (v != null) {
          final parsed = double.tryParse(v.toString());
          if (parsed != null) return parsed;
        }
      }
      return null;
    }

    return GangTelemetry(
      voltage: readNum(const ['voltage', 'vrms']),
      current: readNum(const ['current', 'irms']),
      powerWatts: readNum(const [
        'powerWatts',
        'power_watts',
        'watts',
        'power',
      ]),
      energyKwh: readNum(const ['energyKwh', 'energy_kwh', 'kwh', 'energy']),
      powerFactor: readOptNum(const ['powerFactor', 'power_factor', 'pf']),
      frequency: readOptNum(const ['frequency', 'hz']),
      timestamp: ((map['timestamp'] ?? 0) as num).toInt(),
    );
  }
}

/// Live runtime state for a single gang from
/// `/device_runtime/{deviceId}/gangs/{gangId}`.
class GangRuntime {
  const GangRuntime({
    required this.gangId,
    this.relayCmd = false,
    this.relayState,
    this.telemetry,
  });

  final String gangId;
  final bool relayCmd;

  /// Hardware-mirrored relay state reported by ESP32. Null if not reported yet.
  final bool? relayState;
  final GangTelemetry? telemetry;

  /// True when a command was sent but hardware has not yet mirrored it.
  bool get isPendingConfirmation =>
      relayState != null && relayState != relayCmd;

  factory GangRuntime.fromMap(String gangId, Map<dynamic, dynamic>? map) {
    if (map == null) return GangRuntime(gangId: gangId);
    final telemetryRaw = map['telemetry'];
    return GangRuntime(
      gangId: gangId,
      relayCmd: (map['relayCmd'] ?? map['relay_cmd']) == true,
      relayState: map.containsKey('relayState')
          ? map['relayState'] == true
          : (map.containsKey('relay') ? map['relay'] == true : null),
      telemetry: telemetryRaw is Map
          ? GangTelemetry.fromMap(telemetryRaw.cast<dynamic, dynamic>())
          : null,
    );
  }
}

/// Combined read-only view merging physical spec, household config, and live runtime.
class ResolvedGang {
  const ResolvedGang({required this.spec, this.config, this.runtime});

  final GangSpec spec;
  final GangConfig? config;
  final GangRuntime? runtime;

  String get gangId => spec.gangId;
  int get gangNumber => spec.gangNumber;
  String get displayName => (config?.customName.trim().isNotEmpty ?? false)
      ? config!.customName.trim()
      : 'Gang ${spec.gangNumber > 0 ? spec.gangNumber : spec.gangId}';
  bool get hasRelay => spec.hasRelay;
  bool get hasMonitoring => spec.hasMonitoring;
  bool get relayCmd => runtime?.relayCmd ?? false;
  bool? get relayState => runtime?.relayState;
  bool get isPendingConfirmation => runtime?.isPendingConfirmation ?? false;
  String? get legacyRelayPath => config?.legacyRelayPath;
  GangTelemetry? get telemetry => runtime?.telemetry;
}
