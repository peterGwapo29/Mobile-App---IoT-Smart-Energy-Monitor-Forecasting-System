import '../services/device_capability_resolver.dart';
import 'gang_model.dart';
import 'physical_device_model.dart';

/// Household-owned assignment from `/households/{houseId}/devices/{deviceId}`.
class HouseholdDevice {
  const HouseholdDevice({
    required this.deviceId,
    required this.customName,
    this.roomId,
    required this.registeredAt,
    this.voiceCommandsEnabled = false,
    this.gangs = const <String, GangConfig>{},
  });

  final String deviceId;
  final String customName;
  final String? roomId;
  final int registeredAt;
  final bool voiceCommandsEnabled;
  final Map<String, GangConfig> gangs;

  factory HouseholdDevice.fromMap(String deviceId, Map<dynamic, dynamic> map) {
    final gangsRaw = map['gangs'];
    final gangs = <String, GangConfig>{};
    if (gangsRaw is Map) {
      for (final entry in gangsRaw.entries) {
        if (entry.value is Map) {
          final gangId = entry.key.toString();
          gangs[gangId] = GangConfig.fromMap(
            gangId,
            (entry.value as Map).cast<dynamic, dynamic>(),
          );
        }
      }
    }
    final roomRaw = map['roomId']?.toString().trim();
    return HouseholdDevice(
      deviceId: deviceId,
      customName: (map['customName'] ?? deviceId).toString(),
      roomId: (roomRaw != null && roomRaw.isNotEmpty) ? roomRaw : null,
      registeredAt: ((map['registeredAt'] ?? 0) as num).toInt(),
      voiceCommandsEnabled: map['voiceCommandsEnabled'] == true,
      gangs: gangs,
    );
  }

  Map<String, dynamic> toMap() => <String, dynamic>{
    'customName': customName,
    if (roomId != null && roomId!.isNotEmpty) 'roomId': roomId,
    'registeredAt': registeredAt,
    'voiceCommandsEnabled': voiceCommandsEnabled,
    'gangs': gangs.map((k, v) => MapEntry(k, v.toMap())),
  };

  HouseholdDevice copyWith({
    String? customName,
    String? roomId,
    int? registeredAt,
    bool? voiceCommandsEnabled,
    Map<String, GangConfig>? gangs,
  }) {
    return HouseholdDevice(
      deviceId: deviceId,
      customName: customName ?? this.customName,
      roomId: roomId ?? this.roomId,
      registeredAt: registeredAt ?? this.registeredAt,
      voiceCommandsEnabled: voiceCommandsEnabled ?? this.voiceCommandsEnabled,
      gangs: gangs ?? this.gangs,
    );
  }
}

/// Composite view combining household assignment, trusted physical metadata,
/// and live hardware runtime state for UI rendering.
class RegisteredDeviceView {
  const RegisteredDeviceView({
    required this.assignment,
    this.physical,
    this.runtime,
  });

  final HouseholdDevice assignment;
  final PhysicalDevice? physical;
  final DeviceRuntime? runtime;

  String get deviceId => assignment.deviceId;
  String get displayName => assignment.customName.trim().isNotEmpty
      ? assignment.customName.trim()
      : (physical?.hardwareModel.isNotEmpty == true
            ? physical!.hardwareModel
            : deviceId);
  String? get roomId => assignment.roomId;
  bool get isOnline => runtime?.online ?? false;
  ScaleDeviceType get deviceType =>
      physical?.deviceType ?? ScaleDeviceType.unknown;
  bool get isVoiceControlEnabled =>
      DeviceCapabilityResolver.supportsVoiceCommands(
        deviceType,
        enabled: assignment.voiceCommandsEnabled,
      );

  /// Resolves gangs in ascending physical order, merging registry specs,
  /// user gang config, and live runtime state.
  List<ResolvedGang> get gangs {
    if (physical != null && physical!.gangSpecs.isNotEmpty) {
      return physical!.orderedGangSpecs.map((spec) {
        return ResolvedGang(
          spec: spec,
          config: assignment.gangs[spec.gangId],
          runtime: runtime?.gangs[spec.gangId],
        );
      }).toList();
    }
    // Fallback if physical metadata has not arrived yet: synthesize from config.
    final entries = assignment.gangs.entries.toList()
      ..sort((a, b) => a.key.compareTo(b.key));
    return entries.asMap().entries.map((entry) {
      final idx = entry.key + 1;
      final cfg = entry.value.value;
      return ResolvedGang(
        spec: GangSpec(
          gangId: cfg.gangId,
          gangNumber: idx,
          hasRelay: false,
          hasMonitoring: true,
        ),
        config: cfg,
        runtime: runtime?.gangs[cfg.gangId],
      );
    }).toList();
  }

  double get totalPowerWatts =>
      gangs.fold(0.0, (sum, g) => sum + (g.telemetry?.powerWatts ?? 0.0));

  double get totalEnergyKwh =>
      gangs.fold(0.0, (sum, g) => sum + (g.telemetry?.energyKwh ?? 0.0));
}
