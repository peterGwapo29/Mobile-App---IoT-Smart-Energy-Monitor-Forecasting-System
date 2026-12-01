import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_database/firebase_database.dart';

import '../models/device_capabilities_model.dart';
import '../models/gang_model.dart';
import '../models/household_device_model.dart';
import '../models/physical_device_model.dart';
import 'claim_token_hasher.dart';

enum DeviceRegistrationErrorCode {
  notFound,
  invalidMetadata,
  invalidClaimToken,
  alreadyClaimedBySelf,
  alreadyClaimedByOther,
  disabled,
  revoked,
  unauthorized,
  permissionDenied,
  transactionConflict,
  timeout,
  networkError,
  offlinePending,
}

class DeviceRegistrationException implements Exception {
  const DeviceRegistrationException(this.code, this.message);

  final DeviceRegistrationErrorCode code;
  final String message;

  @override
  String toString() => 'DeviceRegistrationException(${code.name}): $message';
}

/// Manages reads/writes for:
/// - Global physical device registry (`/device_registry/{deviceId}`)
/// - Live hardware runtime state (`/device_runtime/{deviceId}`)
/// - Household device assignments (`/households/{houseId}/devices/{deviceId}`)
class DeviceRegistryService {
  DeviceRegistryService({
    required this.firebaseEnabled,
    Future<PhysicalDevice> Function(String deviceId)?
    fetchPhysicalDeviceOverride,
    Future<void> Function(Map<String, Object?> updates)?
    atomicMultiPathUpdateOverride,
  }) : _fetchPhysicalDeviceOverride = fetchPhysicalDeviceOverride,
       _atomicMultiPathUpdateOverride = atomicMultiPathUpdateOverride {
    if (!firebaseEnabled) {
      _seedDemoData();
    }
  }

  final bool firebaseEnabled;
  final Future<PhysicalDevice> Function(String deviceId)?
  _fetchPhysicalDeviceOverride;
  final Future<void> Function(Map<String, Object?> updates)?
  _atomicMultiPathUpdateOverride;

  FirebaseDatabase get _db => FirebaseDatabase.instance;

  // Demo-mode in-memory backing stores.
  final Map<String, PhysicalDevice> _demoRegistry = <String, PhysicalDevice>{};
  final Map<String, String> _demoClaimTokenHashes = <String, String>{};
  final Map<String, bool> _demoRevokedTokens = <String, bool>{};
  final Map<String, String> _demoSerialToDeviceId = <String, String>{};
  final Map<String, DeviceRuntime> _demoRuntime = <String, DeviceRuntime>{};
  final Map<String, Map<String, HouseholdDevice>> _demoHouseholdDevices =
      <String, Map<String, HouseholdDevice>>{};
  final StreamController<void> _demoUpdates =
      StreamController<void>.broadcast();

  List<PhysicalDevice> get demoDevices =>
      _demoRegistry.values.toList(growable: false);

  bool hasDemoDevice(String deviceId) => _demoRegistry.containsKey(deviceId);

  bool hasDemoSerial(String normalizedSerial) =>
      _demoSerialToDeviceId.containsKey(normalizedSerial);

  void registerDemoProvisionedDevice({
    required PhysicalDevice device,
    required String claimTokenHash,
    required String normalizedSerial,
  }) {
    _demoRegistry[device.deviceId] = device;
    _demoClaimTokenHashes[device.deviceId] = claimTokenHash;
    _demoRevokedTokens[device.deviceId] = false;
    _demoSerialToDeviceId[normalizedSerial] = device.deviceId;
    _demoRuntime.putIfAbsent(
      device.deviceId,
      () => DeviceRuntime(
        deviceId: device.deviceId,
        online: false,
        firmwareVersion: device.firmwareVersion,
      ),
    );
    _demoUpdates.add(null);
  }

  void updateDemoProvisionedDevice(
    PhysicalDevice updated, {
    bool? revokeToken,
  }) {
    _demoRegistry[updated.deviceId] = updated;
    if (revokeToken != null) {
      _demoRevokedTokens[updated.deviceId] = revokeToken;
    }
    _demoUpdates.add(null);
  }

  String _safeKey(String raw) {
    final safe = raw.replaceAll(RegExp(r'[.#$\[\]/]'), '_').trim();
    return safe.isEmpty ? 'house_demo' : safe;
  }

  void _seedDemoData() {
    const sw2 = PhysicalDevice(
      deviceId: 'SV-SW2-DEMO01',
      serialNumber: 'SN-DEMO-SW2-01',
      deviceType: ScaleDeviceType.switchDevice,
      hardwareModel: 'SV-SW-2G',
      hardwareVersion: '1.0',
      gangCount: 2,
      claimStatus: DeviceClaimStatus.claimed,
      ownerHouseId: 'house_demo',
      capabilities: DeviceCapabilities(relayControl: true),
      gangSpecs: <String, GangSpec>{
        'gang_1': GangSpec(
          gangId: 'gang_1',
          gangNumber: 1,
          hasRelay: true,
          hasMonitoring: false,
        ),
        'gang_2': GangSpec(
          gangId: 'gang_2',
          gangNumber: 2,
          hasRelay: true,
          hasMonitoring: false,
        ),
      },
    );

    const skt2 = PhysicalDevice(
      deviceId: 'SV-SKT2-DEMO02',
      serialNumber: 'SN-DEMO-SKT2-02',
      deviceType: ScaleDeviceType.socket,
      hardwareModel: 'SV-SKT-2G-PZEM',
      hardwareVersion: '1.0',
      gangCount: 2,
      claimStatus: DeviceClaimStatus.unclaimed,
      capabilities: DeviceCapabilities(
        relayControl: true,
        electricityMonitoring: true,
        voltageMonitoring: true,
        currentMonitoring: true,
        activePowerMonitoring: true,
        energyMonitoring: true,
        powerFactorMonitoring: true,
        frequencyMonitoring: true,
      ),
      gangSpecs: <String, GangSpec>{
        'gang_1': GangSpec(
          gangId: 'gang_1',
          gangNumber: 1,
          hasRelay: true,
          hasMonitoring: true,
          sensorType: GangSensorType.pzem004t,
          sensorChannel: 'pzem_1',
        ),
        'gang_2': GangSpec(
          gangId: 'gang_2',
          gangNumber: 2,
          hasRelay: true,
          hasMonitoring: true,
          sensorType: GangSensorType.pzem004t,
          sensorChannel: 'pzem_2',
        ),
      },
    );

    const otherSw3 = PhysicalDevice(
      deviceId: 'SV-SW3-OTHER03',
      serialNumber: 'SN-DEMO-SW3-03',
      deviceType: ScaleDeviceType.switchDevice,
      hardwareModel: 'SV-SW-3G',
      hardwareVersion: '1.0',
      gangCount: 3,
      claimStatus: DeviceClaimStatus.claimed,
      ownerHouseId: 'house_other',
      capabilities: DeviceCapabilities(relayControl: true),
      gangSpecs: <String, GangSpec>{
        'gang_1': GangSpec(
          gangId: 'gang_1',
          gangNumber: 1,
          hasRelay: true,
          hasMonitoring: false,
        ),
        'gang_2': GangSpec(
          gangId: 'gang_2',
          gangNumber: 2,
          hasRelay: true,
          hasMonitoring: false,
        ),
        'gang_3': GangSpec(
          gangId: 'gang_3',
          gangNumber: 3,
          hasRelay: true,
          hasMonitoring: false,
        ),
      },
    );

    _demoRegistry[sw2.deviceId] = sw2;
    _demoRegistry[skt2.deviceId] = skt2;
    _demoRegistry[otherSw3.deviceId] = otherSw3;
    _demoSerialToDeviceId['SN-DEMO-SW2-01'] = sw2.deviceId;
    _demoSerialToDeviceId['SN-DEMO-SKT2-02'] = skt2.deviceId;
    _demoSerialToDeviceId['SN-DEMO-SW3-03'] = otherSw3.deviceId;

    _demoClaimTokenHashes[sw2.deviceId] = ClaimTokenHasher.hashToken(
      '11112222333344445555666677778888',
    );
    _demoClaimTokenHashes[skt2.deviceId] = ClaimTokenHasher.hashToken(
      '0123456789abcdef0123456789abcdef',
    );
    _demoClaimTokenHashes[otherSw3.deviceId] = ClaimTokenHasher.hashToken(
      'fedcba9876543210fedcba9876543210',
    );

    _demoRuntime[sw2.deviceId] = const DeviceRuntime(
      deviceId: 'SV-SW2-DEMO01',
      online: true,
      firmwareVersion: '1.0.0-demo',
      gangs: <String, GangRuntime>{
        'gang_1': GangRuntime(
          gangId: 'gang_1',
          relayCmd: true,
          relayState: true,
        ),
        'gang_2': GangRuntime(
          gangId: 'gang_2',
          relayCmd: false,
          relayState: false,
        ),
      },
    );

    _demoRuntime[skt2.deviceId] = const DeviceRuntime(
      deviceId: 'SV-SKT2-DEMO02',
      online: true,
      firmwareVersion: '2.0.0-demo',
      gangs: <String, GangRuntime>{
        'gang_1': GangRuntime(
          gangId: 'gang_1',
          relayCmd: true,
          relayState: true,
          telemetry: GangTelemetry(
            voltage: 220.4,
            current: 1.42,
            powerWatts: 304.2,
            energyKwh: 1.42,
            powerFactor: 0.97,
            frequency: 60.0,
          ),
        ),
        'gang_2': GangRuntime(
          gangId: 'gang_2',
          relayCmd: false,
          relayState: false,
          telemetry: GangTelemetry(
            voltage: 220.4,
            current: 0.0,
            powerWatts: 0.0,
            energyKwh: 0.74,
            powerFactor: 0.0,
            frequency: 60.0,
          ),
        ),
      },
    );

    _demoHouseholdDevices['house_demo'] = <String, HouseholdDevice>{
      sw2.deviceId: const HouseholdDevice(
        deviceId: 'SV-SW2-DEMO01',
        customName: 'Main Wall Switch',
        roomId: 'room_living',
        registeredAt: 1764580000000,
        gangs: <String, GangConfig>{
          'gang_1': GangConfig(
            gangId: 'gang_1',
            customName: 'Switch 1',
            applianceType: 'light',
            legacyRelayPath: 'switches/switch_gang_1/relayCmd',
          ),
          'gang_2': GangConfig(
            gangId: 'gang_2',
            customName: 'Switch 2',
            applianceType: 'light',
            legacyRelayPath: 'switches/switch_gang_2/relayCmd',
          ),
        },
      ),
    };
  }

  /// Fetches trusted physical device metadata from `/device_registry/{deviceId}`.
  Future<PhysicalDevice> fetchPhysicalDevice(String deviceId) async {
    final cleanId = deviceId.trim();
    if (cleanId.isEmpty) {
      throw const DeviceRegistrationException(
        DeviceRegistrationErrorCode.notFound,
        'Device ID is empty.',
      );
    }

    if (_fetchPhysicalDeviceOverride != null) {
      try {
        final device = await _fetchPhysicalDeviceOverride(cleanId);
        if (!device.hasValidMetadata) {
          throw const DeviceRegistrationException(
            DeviceRegistrationErrorCode.invalidMetadata,
            'Device metadata is incomplete or invalid.',
          );
        }
        return device;
      } on DeviceRegistrationException {
        rethrow;
      } on TimeoutException {
        throw const DeviceRegistrationException(
          DeviceRegistrationErrorCode.timeout,
          'Timed out while looking up device metadata.',
        );
      } catch (e) {
        throw DeviceRegistrationException(
          DeviceRegistrationErrorCode.networkError,
          'Unable to retrieve device metadata: ${_sanitizeError(e)}',
        );
      }
    }

    if (!firebaseEnabled) {
      final device = _demoRegistry[cleanId];
      if (device == null) {
        throw const DeviceRegistrationException(
          DeviceRegistrationErrorCode.notFound,
          'Device not found in ScaleVision registry.',
        );
      }
      if (!device.hasValidMetadata) {
        throw const DeviceRegistrationException(
          DeviceRegistrationErrorCode.invalidMetadata,
          'Device metadata is incomplete or invalid.',
        );
      }
      return device;
    }

    try {
      final snap = await _db
          .ref('device_registry/$cleanId')
          .get()
          .timeout(const Duration(seconds: 12));
      if (!snap.exists || snap.value is! Map) {
        throw const DeviceRegistrationException(
          DeviceRegistrationErrorCode.notFound,
          'Device not found in ScaleVision registry.',
        );
      }
      final device = PhysicalDevice.fromMap(
        cleanId,
        (snap.value as Map).cast<dynamic, dynamic>(),
      );
      if (!device.hasValidMetadata) {
        throw const DeviceRegistrationException(
          DeviceRegistrationErrorCode.invalidMetadata,
          'Device metadata is incomplete or invalid.',
        );
      }
      return device;
    } on DeviceRegistrationException {
      rethrow;
    } on TimeoutException {
      throw const DeviceRegistrationException(
        DeviceRegistrationErrorCode.timeout,
        'Connection timed out while checking device registry.',
      );
    } on FirebaseException catch (e) {
      if (e.code.toLowerCase() == 'permission-denied') {
        throw const DeviceRegistrationException(
          DeviceRegistrationErrorCode.alreadyClaimedByOther,
          'This device is already registered to another household or unavailable.',
        );
      }
      throw const DeviceRegistrationException(
        DeviceRegistrationErrorCode.networkError,
        'Unable to reach Firebase device registry. Please try again.',
      );
    } catch (_) {
      throw const DeviceRegistrationException(
        DeviceRegistrationErrorCode.networkError,
        'Failed to fetch device metadata. Check your connection.',
      );
    }
  }

  /// Validates whether [device] can be claimed by [houseId].
  void validateClaimEligibility({
    required PhysicalDevice device,
    required String houseId,
  }) {
    if (!device.hasValidMetadata) {
      throw const DeviceRegistrationException(
        DeviceRegistrationErrorCode.invalidMetadata,
        'Device metadata is incomplete or mismatched.',
      );
    }
    if (device.claimStatus == DeviceClaimStatus.disabled) {
      throw const DeviceRegistrationException(
        DeviceRegistrationErrorCode.disabled,
        'This device is disabled and cannot be registered.',
      );
    }
    if (device.claimStatus == DeviceClaimStatus.revoked) {
      throw const DeviceRegistrationException(
        DeviceRegistrationErrorCode.revoked,
        'This device claim code has been revoked.',
      );
    }
    if (device.isOwnedBy(houseId)) {
      throw const DeviceRegistrationException(
        DeviceRegistrationErrorCode.alreadyClaimedBySelf,
        'This device is already registered to your household.',
      );
    }
    if (!device.isUnclaimed) {
      throw const DeviceRegistrationException(
        DeviceRegistrationErrorCode.alreadyClaimedByOther,
        'This device is already registered to another household.',
      );
    }
  }

  /// Atomically claims [device] in `/device_registry/{deviceId}` and links it
  /// to `/households/{houseId}/devices/{deviceId}` in a single RTDB multi-path
  /// update so no partial registration can occur.
  Future<void> claimAndRegisterDevice({
    required String houseId,
    required PhysicalDevice device,
    required HouseholdDevice assignment,
    String? claimTokenHash,
  }) async {
    final cleanHouseId = houseId.trim();
    if (cleanHouseId.isEmpty) {
      throw const DeviceRegistrationException(
        DeviceRegistrationErrorCode.unauthorized,
        'You must be signed in to register a device.',
      );
    }

    final safeHouseId = _safeKey(cleanHouseId);
    validateClaimEligibility(device: device, houseId: safeHouseId);

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final finalAssignment = assignment.copyWith(registeredAt: nowMs);

    if (!firebaseEnabled && _atomicMultiPathUpdateOverride == null) {
      final current = _demoRegistry[device.deviceId];
      if (current == null) {
        throw const DeviceRegistrationException(
          DeviceRegistrationErrorCode.notFound,
          'Device not found in ScaleVision registry.',
        );
      }
      validateClaimEligibility(device: current, houseId: safeHouseId);

      if (_demoRevokedTokens[device.deviceId] == true) {
        throw const DeviceRegistrationException(
          DeviceRegistrationErrorCode.revoked,
          'This device claim code has been revoked.',
        );
      }

      if (claimTokenHash != null && claimTokenHash.isNotEmpty) {
        final expectedHash = _demoClaimTokenHashes[device.deviceId];
        if (expectedHash != null && expectedHash != claimTokenHash) {
          throw const DeviceRegistrationException(
            DeviceRegistrationErrorCode.invalidClaimToken,
            'Invalid claim credential. Check the device QR label and try again.',
          );
        }
      }

      _demoRegistry[device.deviceId] = current.copyWith(
        claimStatus: DeviceClaimStatus.claimed,
        ownerHouseId: safeHouseId,
        claimedAt: nowMs,
        updatedAt: nowMs,
      );
      _demoHouseholdDevices.putIfAbsent(
        safeHouseId,
        () => <String, HouseholdDevice>{},
      )[device.deviceId] = finalAssignment;
      _demoUpdates.add(null);
      return;
    }

    final tokenHash = claimTokenHash?.trim() ?? '';
    if (tokenHash.isEmpty) {
      throw const DeviceRegistrationException(
        DeviceRegistrationErrorCode.invalidClaimToken,
        'Missing claim credential.',
      );
    }

    final updates = <String, Object?>{
      'device_registry/${device.deviceId}/claimStatus':
          DeviceClaimStatus.claimed.wireValue,
      'device_registry/${device.deviceId}/ownerHouseId': safeHouseId,
      'device_registry/${device.deviceId}/claimedAt': nowMs,
      'device_registry/${device.deviceId}/claimProofHash': tokenHash,
      'households/$safeHouseId/devices/${device.deviceId}': <String, dynamic>{
        ...finalAssignment.toMap(),
        'deviceType': device.deviceType.wireValue,
        'gangCount': device.gangCount,
        'updatedAt': nowMs,
      },
    };

    try {
      if (_atomicMultiPathUpdateOverride != null) {
        await _atomicMultiPathUpdateOverride(updates);
      } else {
        await _db.ref().update(updates).timeout(const Duration(seconds: 15));
      }
    } on DeviceRegistrationException {
      rethrow;
    } on TimeoutException {
      throw const DeviceRegistrationException(
        DeviceRegistrationErrorCode.timeout,
        'Registration timed out. Please verify your connection and retry.',
      );
    } catch (e) {
      await _mapClaimFailure(
        error: e,
        deviceId: device.deviceId,
        houseId: safeHouseId,
      );
    }
  }

  Future<Never> _mapClaimFailure({
    required Object error,
    required String deviceId,
    required String houseId,
  }) async {
    final lower = error.toString().toLowerCase();
    final isPermissionOrConflict =
        (error is FirebaseException &&
            error.code.toLowerCase() == 'permission-denied') ||
        lower.contains('permission-denied') ||
        lower.contains('permission_denied') ||
        lower.contains('conflict');

    if (isPermissionOrConflict) {
      try {
        final latest = await fetchPhysicalDevice(deviceId);
        if (latest.claimStatus == DeviceClaimStatus.disabled) {
          throw const DeviceRegistrationException(
            DeviceRegistrationErrorCode.disabled,
            'This device is disabled and cannot be registered.',
          );
        }
        if (latest.claimStatus == DeviceClaimStatus.revoked) {
          throw const DeviceRegistrationException(
            DeviceRegistrationErrorCode.revoked,
            'This device claim code has been revoked.',
          );
        }
        if (latest.isOwnedBy(houseId)) {
          throw const DeviceRegistrationException(
            DeviceRegistrationErrorCode.alreadyClaimedBySelf,
            'This device is already registered to your household.',
          );
        }
        if (!latest.isUnclaimed) {
          throw const DeviceRegistrationException(
            DeviceRegistrationErrorCode.transactionConflict,
            'This device was just claimed by another household.',
          );
        }
        // Still unclaimed -> RTDB rules rejected claimProofHash or revocation.
        throw const DeviceRegistrationException(
          DeviceRegistrationErrorCode.invalidClaimToken,
          'Claim verification failed. Please check the QR label.',
        );
      } on DeviceRegistrationException {
        rethrow;
      } catch (_) {
        throw const DeviceRegistrationException(
          DeviceRegistrationErrorCode.permissionDenied,
          'Device claim rejected by Firebase security rules.',
        );
      }
    }

    throw const DeviceRegistrationException(
      DeviceRegistrationErrorCode.networkError,
      'Failed to complete device registration. Please try again.',
    );
  }

  String _sanitizeError(Object error) {
    final raw = error.toString();
    if (raw.length > 120) return '${raw.substring(0, 120)}...';
    return raw;
  }

  /// Updates user-configurable metadata (name, room, gang names) for a
  /// registered household device.
  Future<void> updateHouseholdDevice({
    required String houseId,
    required HouseholdDevice assignment,
  }) async {
    final safeHouseId = _safeKey(houseId);
    if (!firebaseEnabled) {
      _demoHouseholdDevices.putIfAbsent(
        safeHouseId,
        () => <String, HouseholdDevice>{},
      )[assignment.deviceId] = assignment;
      _demoUpdates.add(null);
      return;
    }

    await _db
        .ref('households/$safeHouseId/devices/${assignment.deviceId}')
        .set(assignment.toMap());
  }

  /// Removes a device from the household and releases ownership in the registry
  /// so it can be reassigned in the future.
  Future<void> unregisterDevice({
    required String houseId,
    required String deviceId,
  }) async {
    final safeHouseId = _safeKey(houseId);
    if (!firebaseEnabled) {
      _demoHouseholdDevices[safeHouseId]?.remove(deviceId);
      final current = _demoRegistry[deviceId];
      if (current != null && current.isOwnedBy(safeHouseId)) {
        _demoRegistry[deviceId] = PhysicalDevice(
          deviceId: current.deviceId,
          serialNumber: current.serialNumber,
          deviceType: current.deviceType,
          hardwareModel: current.hardwareModel,
          hardwareVersion: current.hardwareVersion,
          gangCount: current.gangCount,
          claimStatus: DeviceClaimStatus.unclaimed,
          ownerHouseId: null,
          claimedAt: null,
          createdAt: current.createdAt,
          capabilities: current.capabilities,
          gangSpecs: current.gangSpecs,
        );
      }
      _demoUpdates.add(null);
      return;
    }

    final updates = <String, Object?>{
      'device_registry/$deviceId/claimStatus':
          DeviceClaimStatus.unclaimed.wireValue,
      'device_registry/$deviceId/ownerHouseId': null,
      'device_registry/$deviceId/claimedAt': null,
      'device_registry/$deviceId/claimProofHash': null,
      'households/$safeHouseId/devices/$deviceId': null,
    };
    await _db.ref().update(updates);
  }

  /// Streams all household device assignments under `/households/{houseId}/devices`.
  Stream<Map<String, HouseholdDevice>> watchHouseholdDevices(String houseId) {
    final safeHouseId = _safeKey(houseId);
    if (!firebaseEnabled) {
      Map<String, HouseholdDevice> current() =>
          Map<String, HouseholdDevice>.from(
            _demoHouseholdDevices[safeHouseId] ??
                const <String, HouseholdDevice>{},
          );
      return _startWith(_demoUpdates.stream.map((_) => current()), current);
    }

    return _db
        .ref('households/$safeHouseId/devices')
        .onValue
        .map((event) {
          final raw = event.snapshot.value;
          if (raw is! Map) return <String, HouseholdDevice>{};
          final out = <String, HouseholdDevice>{};
          for (final entry in raw.entries) {
            if (entry.value is Map) {
              final id = entry.key.toString();
              out[id] = HouseholdDevice.fromMap(
                id,
                (entry.value as Map).cast<dynamic, dynamic>(),
              );
            }
          }
          return out;
        })
        .handleError((_) => <String, HouseholdDevice>{});
  }

  /// Streams trusted physical metadata for a single device.
  Stream<PhysicalDevice?> watchPhysicalDevice(String deviceId) {
    if (!firebaseEnabled) {
      return _startWith(
        _demoUpdates.stream.map((_) => _demoRegistry[deviceId]),
        () => _demoRegistry[deviceId],
      );
    }

    return _db
        .ref('device_registry/$deviceId')
        .onValue
        .map((event) {
          final raw = event.snapshot.value;
          if (raw is! Map) return null;
          return PhysicalDevice.fromMap(deviceId, raw.cast<dynamic, dynamic>());
        })
        .handleError((_) => null);
  }

  /// Streams live runtime state & telemetry from `/device_runtime/{deviceId}`.
  Stream<DeviceRuntime> watchDeviceRuntime(String deviceId) {
    if (!firebaseEnabled) {
      DeviceRuntime current() =>
          _demoRuntime[deviceId] ?? DeviceRuntime(deviceId: deviceId);
      return _startWith(_demoUpdates.stream.map((_) => current()), current);
    }

    return _db
        .ref('device_runtime/$deviceId')
        .onValue
        .map((event) {
          final raw = event.snapshot.value;
          if (raw is! Map) return DeviceRuntime(deviceId: deviceId);
          return DeviceRuntime.fromMap(deviceId, raw.cast<dynamic, dynamic>());
        })
        .handleError((_) => DeviceRuntime(deviceId: deviceId));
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
    _demoUpdates.close();
  }
}
