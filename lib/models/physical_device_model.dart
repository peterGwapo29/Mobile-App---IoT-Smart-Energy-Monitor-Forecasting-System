import 'device_capabilities_model.dart';
import 'gang_model.dart';

enum ScaleDeviceType {
  switchDevice,
  socket,
  hybrid,
  unknown;

  static ScaleDeviceType fromString(String? raw) {
    switch (raw?.trim().toLowerCase()) {
      case 'switch':
        return ScaleDeviceType.switchDevice;
      case 'socket':
      case 'outlet':
        return ScaleDeviceType.socket;
      case 'hybrid':
        return ScaleDeviceType.hybrid;
      default:
        return ScaleDeviceType.unknown;
    }
  }

  String get wireValue {
    switch (this) {
      case ScaleDeviceType.switchDevice:
        return 'switch';
      case ScaleDeviceType.socket:
        return 'socket';
      case ScaleDeviceType.hybrid:
        return 'hybrid';
      case ScaleDeviceType.unknown:
        return 'unknown';
    }
  }

  String get displayLabel {
    switch (this) {
      case ScaleDeviceType.switchDevice:
        return 'Smart Switch';
      case ScaleDeviceType.socket:
        return 'Monitoring Socket';
      case ScaleDeviceType.hybrid:
        return 'Hybrid Device';
      case ScaleDeviceType.unknown:
        return 'Unknown Device';
    }
  }
}

enum DeviceClaimStatus {
  unclaimed,
  claimed,
  disabled,
  revoked,
  unknown;

  static DeviceClaimStatus fromString(String? raw) {
    switch (raw?.trim().toLowerCase()) {
      case 'unclaimed':
        return DeviceClaimStatus.unclaimed;
      case 'claimed':
        return DeviceClaimStatus.claimed;
      case 'disabled':
        return DeviceClaimStatus.disabled;
      case 'revoked':
        return DeviceClaimStatus.revoked;
      default:
        return DeviceClaimStatus.unknown;
    }
  }

  String get wireValue {
    switch (this) {
      case DeviceClaimStatus.unclaimed:
        return 'unclaimed';
      case DeviceClaimStatus.claimed:
        return 'claimed';
      case DeviceClaimStatus.disabled:
        return 'disabled';
      case DeviceClaimStatus.revoked:
        return 'revoked';
      case DeviceClaimStatus.unknown:
        return 'unknown';
    }
  }

  String get displayLabel {
    switch (this) {
      case DeviceClaimStatus.unclaimed:
        return 'Unclaimed';
      case DeviceClaimStatus.claimed:
        return 'Claimed';
      case DeviceClaimStatus.disabled:
        return 'Disabled';
      case DeviceClaimStatus.revoked:
        return 'Revoked';
      case DeviceClaimStatus.unknown:
        return 'Unknown';
    }
  }
}

/// Trusted physical device metadata from `/device_registry/{deviceId}`.
class PhysicalDevice {
  const PhysicalDevice({
    required this.deviceId,
    required this.serialNumber,
    required this.deviceType,
    required this.hardwareModel,
    required this.hardwareVersion,
    required this.gangCount,
    required this.claimStatus,
    this.ownerHouseId,
    this.claimedAt,
    this.createdAt,
    this.inventoryLabel,
    this.firmwareVersion,
    this.hardwareNotes,
    this.provisionedBy,
    this.updatedAt,
    this.disabledAt,
    this.revokedAt,
    required this.capabilities,
    required this.gangSpecs,
  });

  final String deviceId;
  final String serialNumber;
  final ScaleDeviceType deviceType;
  final String hardwareModel;
  final String hardwareVersion;
  final int gangCount;
  final DeviceClaimStatus claimStatus;
  final String? ownerHouseId;
  final int? claimedAt;
  final int? createdAt;
  final String? inventoryLabel;
  final String? firmwareVersion;
  final String? hardwareNotes;
  final String? provisionedBy;
  final int? updatedAt;
  final int? disabledAt;
  final int? revokedAt;
  final DeviceCapabilities capabilities;
  final Map<String, GangSpec> gangSpecs;

  String get safeDisplayId {
    final trimmed = deviceId.trim();
    if (trimmed.length <= 12) return trimmed;
    return '${trimmed.substring(0, 6)}...${trimmed.substring(trimmed.length - 4)}';
  }

  /// Validates that factory metadata is structurally complete and trustworthy.
  bool get hasValidMetadata {
    if (deviceId.trim().isEmpty ||
        deviceType == ScaleDeviceType.unknown ||
        claimStatus == DeviceClaimStatus.unknown ||
        gangCount < 1 ||
        gangSpecs.length != gangCount) {
      return false;
    }
    final seenNumbers = <int>{};
    for (final spec in gangSpecs.values) {
      if (spec.gangId.trim().isEmpty || spec.gangNumber < 1) {
        return false;
      }
      if (!seenNumbers.add(spec.gangNumber)) {
        return false;
      }
    }
    return seenNumbers.length == gangCount;
  }

  bool get isUnclaimed =>
      claimStatus == DeviceClaimStatus.unclaimed &&
      (ownerHouseId == null || ownerHouseId!.isEmpty);

  bool isOwnedBy(String houseId) =>
      houseId.isNotEmpty && ownerHouseId == houseId;

  List<GangSpec> get orderedGangSpecs {
    final list = gangSpecs.values.toList()
      ..sort((a, b) {
        final byNum = a.gangNumber.compareTo(b.gangNumber);
        return byNum != 0 ? byNum : a.gangId.compareTo(b.gangId);
      });
    return list;
  }

  factory PhysicalDevice.fromMap(String deviceId, Map<dynamic, dynamic> map) {
    final rawSpecs = map['gangSpecs'];
    final specs = <String, GangSpec>{};
    if (rawSpecs is Map) {
      for (final entry in rawSpecs.entries) {
        if (entry.value is Map) {
          final gangId = entry.key.toString();
          specs[gangId] = GangSpec.fromMap(
            gangId,
            (entry.value as Map).cast<dynamic, dynamic>(),
          );
        }
      }
    }

    final claimedAtRaw = map['claimedAt'];
    final createdAtRaw = map['createdAt'];
    final updatedAtRaw = map['updatedAt'];
    final disabledAtRaw = map['disabledAt'];
    final revokedAtRaw = map['revokedAt'];
    final ownerRaw = map['ownerHouseId']?.toString().trim();

    String? optStr(String key) {
      final v = map[key]?.toString().trim();
      return (v != null && v.isNotEmpty) ? v : null;
    }

    return PhysicalDevice(
      deviceId: deviceId,
      serialNumber: (map['serialNumber'] ?? '').toString(),
      deviceType: ScaleDeviceType.fromString(map['deviceType']?.toString()),
      hardwareModel: (map['hardwareModel'] ?? '').toString(),
      hardwareVersion: (map['hardwareVersion'] ?? '').toString(),
      gangCount: ((map['gangCount'] ?? 0) as num).toInt(),
      claimStatus: DeviceClaimStatus.fromString(map['claimStatus']?.toString()),
      ownerHouseId: (ownerRaw != null && ownerRaw.isNotEmpty) ? ownerRaw : null,
      claimedAt: claimedAtRaw is num ? claimedAtRaw.toInt() : null,
      createdAt: createdAtRaw is num ? createdAtRaw.toInt() : null,
      inventoryLabel: optStr('inventoryLabel'),
      firmwareVersion: optStr('firmwareVersion'),
      hardwareNotes: optStr('hardwareNotes'),
      provisionedBy: optStr('provisionedBy'),
      updatedAt: updatedAtRaw is num ? updatedAtRaw.toInt() : null,
      disabledAt: disabledAtRaw is num ? disabledAtRaw.toInt() : null,
      revokedAt: revokedAtRaw is num ? revokedAtRaw.toInt() : null,
      capabilities: DeviceCapabilities.fromMap(
        map['capabilities'] is Map
            ? (map['capabilities'] as Map).cast<dynamic, dynamic>()
            : null,
      ),
      gangSpecs: specs,
    );
  }

  Map<String, dynamic> toMap() => <String, dynamic>{
    'serialNumber': serialNumber,
    'deviceType': deviceType.wireValue,
    'hardwareModel': hardwareModel,
    'hardwareVersion': hardwareVersion,
    'gangCount': gangCount,
    'claimStatus': claimStatus.wireValue,
    'ownerHouseId': ownerHouseId,
    if (claimedAt != null) 'claimedAt': claimedAt,
    if (createdAt != null) 'createdAt': createdAt,
    if (inventoryLabel != null) 'inventoryLabel': inventoryLabel,
    if (firmwareVersion != null) 'firmwareVersion': firmwareVersion,
    if (hardwareNotes != null) 'hardwareNotes': hardwareNotes,
    if (provisionedBy != null) 'provisionedBy': provisionedBy,
    if (updatedAt != null) 'updatedAt': updatedAt,
    if (disabledAt != null) 'disabledAt': disabledAt,
    if (revokedAt != null) 'revokedAt': revokedAt,
    'capabilities': capabilities.toMap(),
    'gangSpecs': gangSpecs.map((k, v) => MapEntry(k, v.toMap())),
  };

  PhysicalDevice copyWith({
    String? serialNumber,
    ScaleDeviceType? deviceType,
    String? hardwareModel,
    String? hardwareVersion,
    int? gangCount,
    DeviceClaimStatus? claimStatus,
    String? ownerHouseId,
    bool clearOwnerHouseId = false,
    int? claimedAt,
    bool clearClaimedAt = false,
    int? createdAt,
    String? inventoryLabel,
    String? firmwareVersion,
    String? hardwareNotes,
    String? provisionedBy,
    int? updatedAt,
    int? disabledAt,
    bool clearDisabledAt = false,
    int? revokedAt,
    DeviceCapabilities? capabilities,
    Map<String, GangSpec>? gangSpecs,
  }) {
    return PhysicalDevice(
      deviceId: deviceId,
      serialNumber: serialNumber ?? this.serialNumber,
      deviceType: deviceType ?? this.deviceType,
      hardwareModel: hardwareModel ?? this.hardwareModel,
      hardwareVersion: hardwareVersion ?? this.hardwareVersion,
      gangCount: gangCount ?? this.gangCount,
      claimStatus: claimStatus ?? this.claimStatus,
      ownerHouseId: clearOwnerHouseId
          ? null
          : (ownerHouseId ?? this.ownerHouseId),
      claimedAt: clearClaimedAt ? null : (claimedAt ?? this.claimedAt),
      createdAt: createdAt ?? this.createdAt,
      inventoryLabel: inventoryLabel ?? this.inventoryLabel,
      firmwareVersion: firmwareVersion ?? this.firmwareVersion,
      hardwareNotes: hardwareNotes ?? this.hardwareNotes,
      provisionedBy: provisionedBy ?? this.provisionedBy,
      updatedAt: updatedAt ?? this.updatedAt,
      disabledAt: clearDisabledAt ? null : (disabledAt ?? this.disabledAt),
      revokedAt: revokedAt ?? this.revokedAt,
      capabilities: capabilities ?? this.capabilities,
      gangSpecs: gangSpecs ?? this.gangSpecs,
    );
  }
}

/// Live device runtime envelope from `/device_runtime/{deviceId}`.
class DeviceRuntime {
  const DeviceRuntime({
    required this.deviceId,
    this.online = false,
    this.lastSeen = 0,
    this.firmwareVersion,
    this.gangs = const <String, GangRuntime>{},
  });

  final String deviceId;
  final bool online;
  final int lastSeen;
  final String? firmwareVersion;
  final Map<String, GangRuntime> gangs;

  factory DeviceRuntime.fromMap(String deviceId, Map<dynamic, dynamic>? map) {
    if (map == null) return DeviceRuntime(deviceId: deviceId);
    final gangsRaw = map['gangs'];
    final gangs = <String, GangRuntime>{};
    if (gangsRaw is Map) {
      for (final entry in gangsRaw.entries) {
        if (entry.value is Map) {
          final gangId = entry.key.toString();
          gangs[gangId] = GangRuntime.fromMap(
            gangId,
            (entry.value as Map).cast<dynamic, dynamic>(),
          );
        }
      }
    }
    return DeviceRuntime(
      deviceId: deviceId,
      online: map['online'] == true,
      lastSeen: ((map['lastSeen'] ?? 0) as num).toInt(),
      firmwareVersion: map['firmwareVersion']?.toString(),
      gangs: gangs,
    );
  }
}
