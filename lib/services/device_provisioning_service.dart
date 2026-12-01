import 'dart:async';
import 'dart:math';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/foundation.dart';

import '../models/device_capabilities_model.dart';
import '../models/gang_model.dart';
import '../models/physical_device_model.dart';
import '../models/provisioned_device_result.dart';
import 'admin_auth_service.dart';
import 'claim_token_hasher.dart';
import 'connectivity_service.dart';
import 'device_capability_resolver.dart';
import 'device_registry_service.dart';
import 'qr_payload_builder.dart';

enum DeviceProvisioningErrorCode {
  unauthorized,
  offlineNotAllowed,
  invalidInput,
  duplicateDeviceId,
  duplicateSerialNumber,
  duplicateSensorUid,
  notFound,
  invalidStateTransition,
  networkError,
}

class DeviceProvisioningException implements Exception {
  const DeviceProvisioningException(this.code, this.message);

  final DeviceProvisioningErrorCode code;
  final String message;

  @override
  String toString() => 'DeviceProvisioningException(${code.name}): $message';
}

/// Trusted administrative device provisioning, inventory lookup, and lifecycle
/// management service.
///
/// Ordinary household users are blocked both by [AdminAuthService] and by
/// server-side Firebase RTDB rules (`database.rules.json`).
class DeviceProvisioningService {
  DeviceProvisioningService({
    required AdminAuthService adminAuth,
    required DeviceRegistryService registryService,
    required ConnectivityService connectivity,
    required this.firebaseEnabled,
    Future<void> Function(Map<String, Object?> updates)?
    atomicProvisionUpdateOverride,
    Future<List<PhysicalDevice>> Function()? fetchInventoryOverride,
    Future<void> Function(String deviceId, Map<String, Object?> updates)?
    statusUpdateOverride,
    Future<void> Function(Map<String, Object?> updates)? editUpdateOverride,
    Future<void> Function(Map<String, Object?> updates)? deleteUpdateOverride,
    Future<bool> Function(String deviceId)? deviceExistsOverride,
    Future<bool> Function(String normalizedSerial)? serialExistsOverride,
    Future<bool> Function(
      String normalizedSensorUid, {
      String? excludeDeviceId,
    })?
    sensorUidExistsOverride,
    Future<bool> Function(String deviceId)? verifyPersistedOverride,
    void Function(String message)? logOverride,
  }) : _adminAuth = adminAuth,
       _registryService = registryService,
       _connectivity = connectivity,
       _atomicProvisionUpdateOverride = atomicProvisionUpdateOverride,
       _fetchInventoryOverride = fetchInventoryOverride,
       _statusUpdateOverride = statusUpdateOverride,
       _editUpdateOverride = editUpdateOverride,
       _deleteUpdateOverride = deleteUpdateOverride,
       _deviceExistsOverride = deviceExistsOverride,
       _serialExistsOverride = serialExistsOverride,
       _sensorUidExistsOverride = sensorUidExistsOverride,
       _verifyPersistedOverride = verifyPersistedOverride,
       _logOverride = logOverride;

  final AdminAuthService _adminAuth;
  final DeviceRegistryService _registryService;
  final ConnectivityService _connectivity;
  final bool firebaseEnabled;

  final Future<void> Function(Map<String, Object?> updates)?
  _atomicProvisionUpdateOverride;
  final Future<List<PhysicalDevice>> Function()? _fetchInventoryOverride;
  final Future<void> Function(String deviceId, Map<String, Object?> updates)?
  _statusUpdateOverride;
  final Future<void> Function(Map<String, Object?> updates)?
  _editUpdateOverride;
  final Future<void> Function(Map<String, Object?> updates)?
  _deleteUpdateOverride;
  final Future<bool> Function(String deviceId)? _deviceExistsOverride;
  final Future<bool> Function(String normalizedSerial)? _serialExistsOverride;
  final Future<bool> Function(
    String normalizedSensorUid, {
    String? excludeDeviceId,
  })?
  _sensorUidExistsOverride;
  final Future<bool> Function(String deviceId)? _verifyPersistedOverride;
  final void Function(String message)? _logOverride;

  bool get _useLocalDebugStore =>
      !firebaseEnabled || _adminAuth.isDebugMockSession;

  bool get isUsingFirebaseBackend => !_useLocalDebugStore;

  FirebaseDatabase get _db {
    try {
      final app = Firebase.app();
      final url = app.options.databaseURL;
      if (url != null && url.isNotEmpty) {
        return FirebaseDatabase.instanceFor(app: app, databaseURL: url);
      }
    } catch (_) {
      // Fallback to default instance below.
    }
    return FirebaseDatabase.instance;
  }

  Future<void> _ensureDbOnline() async {
    try {
      await _db.goOnline();
    } catch (_) {
      // Ignore if unsupported in unit tests.
    }
  }

  void _log(String message) {
    if (_logOverride != null) {
      _logOverride(message);
    } else if (kDebugMode) {
      debugPrint(message);
    }
  }

  static const String _idAlphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  static final RegExp _deviceIdPattern = RegExp(r'^[A-Za-z0-9_-]{4,64}$');

  /// Generates a collision-resistant device ID using `Random.secure()` while
  /// keeping the ScaleVision naming convention (`SV-SW2-...`, `SV-SKT2-...`).
  static String generateDeviceId({
    required ScaleDeviceType deviceType,
    required int gangCount,
    Random? random,
  }) {
    final rng = random ?? Random.secure();
    final typeCode = switch (deviceType) {
      ScaleDeviceType.switchDevice => 'SW$gangCount',
      ScaleDeviceType.socket => 'SKT$gangCount',
      ScaleDeviceType.hybrid => 'HYB$gangCount',
      ScaleDeviceType.unknown => 'DEV$gangCount',
    };
    final buffer = StringBuffer('SV-$typeCode-');
    for (var i = 0; i < 8; i++) {
      buffer.write(_idAlphabet[rng.nextInt(_idAlphabet.length)]);
    }
    return buffer.toString();
  }

  /// Generates a 256-bit cryptographically secure random claim token (64 hex chars).
  static String generateClaimToken({Random? random}) {
    final rng = random ?? Random.secure();
    final bytes = List<int>.generate(32, (_) => rng.nextInt(256));
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  static String normalizeSerial(String raw) {
    return raw.trim().toUpperCase().replaceAll(RegExp(r'[^A-Z0-9_-]'), '_');
  }

  static String normalizeSensorUid(String raw) {
    return raw.trim().toUpperCase().replaceAll(RegExp(r'[^A-Z0-9_-]'), '_');
  }

  Future<void> _requireAdminAndOnline() async {
    final isAdmin = await _adminAuth.isAuthorizedAdmin();
    if (!isAdmin) {
      throw const DeviceProvisioningException(
        DeviceProvisioningErrorCode.unauthorized,
        'Administrator authorization required.',
      );
    }
    if (!_useLocalDebugStore && !_connectivity.isNetworkOnline) {
      throw const DeviceProvisioningException(
        DeviceProvisioningErrorCode.offlineNotAllowed,
        'Internet connection is required for administrative provisioning.',
      );
    }
  }

  Future<ProvisionedDeviceResult> provisionDevice({
    String? customDeviceId,
    required String inventoryLabel,
    required ScaleDeviceType deviceType,
    String? hardwareModel,
    String hardwareVersion = '1.0',
    required String serialNumber,
    required int gangCount,
    String? firmwareVersion,
    String? hardwareNotes,
    DeviceCapabilities? capabilities,
    required Map<String, GangSpec> gangSpecs,
    bool requireSensorUids = false,
    Random? random,
  }) async {
    await _requireAdminAndOnline();

    final cleanSerial = serialNumber.trim();
    final cleanVersion = hardwareVersion.trim().isEmpty
        ? '1.0'
        : hardwareVersion.trim();
    final cleanLabel = inventoryLabel.trim();
    final cleanFirmware = firmwareVersion?.trim();
    final cleanNotes = hardwareNotes?.trim();

    if ((deviceType != ScaleDeviceType.socket &&
            deviceType != ScaleDeviceType.switchDevice) ||
        cleanSerial.isEmpty ||
        gangCount < 1 ||
        gangCount > 3 ||
        gangSpecs.length != gangCount) {
      throw const DeviceProvisioningException(
        DeviceProvisioningErrorCode.invalidInput,
        'Valid device type (Socket or Switch), serial number, and 1–3 gang specs are required.',
      );
    }

    final resolvedModel =
        (hardwareModel != null && hardwareModel.trim().isNotEmpty)
        ? hardwareModel.trim()
        : DeviceCapabilityResolver.defaultHardwareModel(deviceType, gangCount);

    final resolvedCapabilities = DeviceCapabilityResolver.resolveCapabilities(
      deviceType,
    );
    final normalizedGangSpecs = DeviceCapabilityResolver.normalizeGangSpecs(
      deviceType: deviceType,
      gangSpecs: gangSpecs,
    );

    final normalizedSerial = normalizeSerial(cleanSerial);
    if (normalizedSerial.length < 3) {
      throw const DeviceProvisioningException(
        DeviceProvisioningErrorCode.invalidInput,
        'Serial number must be at least 3 valid characters.',
      );
    }

    String deviceId;
    if (customDeviceId != null && customDeviceId.trim().isNotEmpty) {
      deviceId = customDeviceId.trim();
      if (!_deviceIdPattern.hasMatch(deviceId)) {
        throw const DeviceProvisioningException(
          DeviceProvisioningErrorCode.invalidInput,
          'Device ID must be 4-64 characters using letters, digits, _ or -.',
        );
      }
    } else {
      deviceId = generateDeviceId(
        deviceType: deviceType,
        gangCount: gangCount,
        random: random,
      );
    }

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final adminUid = _adminAuth.currentAdminUid ?? 'admin';

    final device = PhysicalDevice(
      deviceId: deviceId,
      serialNumber: cleanSerial,
      deviceType: deviceType,
      hardwareModel: resolvedModel,
      hardwareVersion: cleanVersion,
      gangCount: gangCount,
      claimStatus: DeviceClaimStatus.unclaimed,
      createdAt: nowMs,
      updatedAt: nowMs,
      inventoryLabel: cleanLabel.isNotEmpty ? cleanLabel : null,
      firmwareVersion: (cleanFirmware != null && cleanFirmware.isNotEmpty)
          ? cleanFirmware
          : null,
      hardwareNotes: (cleanNotes != null && cleanNotes.isNotEmpty)
          ? cleanNotes
          : null,
      provisionedBy: adminUid,
      capabilities: resolvedCapabilities,
      gangSpecs: normalizedGangSpecs,
    );

    if (!device.hasValidMetadata) {
      throw const DeviceProvisioningException(
        DeviceProvisioningErrorCode.invalidInput,
        'Physical gang configuration does not match gang count.',
      );
    }

    await _validateSensorUids(
      gangSpecs: normalizedGangSpecs,
      parentSerialNormalized: normalizedSerial,
      requireSensorUids: requireSensorUids,
    );

    // Check duplicates prior to write.
    if (await _deviceExists(deviceId)) {
      throw DeviceProvisioningException(
        DeviceProvisioningErrorCode.duplicateDeviceId,
        'Device ID $deviceId already exists.',
      );
    }
    if (await _serialExists(normalizedSerial)) {
      throw DeviceProvisioningException(
        DeviceProvisioningErrorCode.duplicateSerialNumber,
        'Serial number $cleanSerial is already provisioned.',
      );
    }

    final claimToken = generateClaimToken(random: random);
    final claimTokenHash = ClaimTokenHasher.hashToken(claimToken);
    final claimQrUri = QrPayloadBuilder.buildClaimUri(
      deviceId: deviceId,
      claimToken: claimToken,
      typeHint: deviceType,
    );

    if (_useLocalDebugStore && _atomicProvisionUpdateOverride == null) {
      _registryService.registerDemoProvisionedDevice(
        device: device,
        claimTokenHash: claimTokenHash,
        normalizedSerial: normalizedSerial,
      );
      _log(
        '[DeviceProvisioning] operation=provisionDevice backend=local_debug_ram deviceId=$deviceId uid=$adminUid persistedToFirebase=false',
      );
      return ProvisionedDeviceResult(
        device: device,
        claimQrUri: claimQrUri,
        provisionedAt: DateTime.fromMillisecondsSinceEpoch(nowMs),
        persistedToFirebase: false,
      );
    }

    final updates = <String, Object?>{
      'device_registry/$deviceId': device.toMap(),
      'device_secrets/$deviceId': <String, Object?>{
        'claimTokenHash': claimTokenHash,
        'claimTokenRevoked': false,
        'createdAt': nowMs,
      },
      'device_serials/$normalizedSerial': deviceId,
    };

    try {
      await _ensureDbOnline();
      _log(
        '[DeviceProvisioning] operation=provisionDevice path=device_registry/$deviceId deviceId=$deviceId uid=$adminUid status=writing',
      );
      if (_atomicProvisionUpdateOverride != null) {
        await _atomicProvisionUpdateOverride(updates);
      } else {
        await _db.ref().update(updates).timeout(const Duration(seconds: 15));
      }
      final verified = await _verifyDevicePersisted(deviceId);
      if (!verified) {
        _log(
          '[DeviceProvisioning] operation=provisionDevice path=device_registry/$deviceId deviceId=$deviceId uid=$adminUid persistedToFirebase=false reason=verify_failed',
        );
        throw const DeviceProvisioningException(
          DeviceProvisioningErrorCode.networkError,
          'Device could not be verified in Firebase device registry. QR code was not issued. Please try again.',
        );
      }
      _log(
        '[DeviceProvisioning] operation=provisionDevice path=device_registry/$deviceId deviceId=$deviceId uid=$adminUid persistedToFirebase=true',
      );
      return ProvisionedDeviceResult(
        device: device,
        claimQrUri: claimQrUri,
        provisionedAt: DateTime.fromMillisecondsSinceEpoch(nowMs),
        persistedToFirebase: true,
      );
    } on DeviceProvisioningException {
      rethrow;
    } on TimeoutException catch (e) {
      _log(
        '[DeviceProvisioning] operation=provisionDevice path=device_registry/$deviceId deviceId=$deviceId uid=$adminUid type=${e.runtimeType} code=timeout',
      );
      throw const DeviceProvisioningException(
        DeviceProvisioningErrorCode.networkError,
        'Provisioning timed out. Check connection and try again.',
      );
    } catch (e) {
      final code = e is FirebaseException ? e.code : 'none';
      _log(
        '[DeviceProvisioning] operation=provisionDevice path=device_registry/$deviceId deviceId=$deviceId uid=$adminUid type=${e.runtimeType} code=$code',
      );
      final lower = e.toString().toLowerCase();
      if (lower.contains('permission-denied') ||
          lower.contains('permission_denied')) {
        if (await _deviceExists(deviceId)) {
          throw DeviceProvisioningException(
            DeviceProvisioningErrorCode.duplicateDeviceId,
            'Device ID $deviceId already exists.',
          );
        }
        if (await _serialExists(normalizedSerial)) {
          throw DeviceProvisioningException(
            DeviceProvisioningErrorCode.duplicateSerialNumber,
            'Serial number $cleanSerial is already provisioned.',
          );
        }
        throw const DeviceProvisioningException(
          DeviceProvisioningErrorCode.unauthorized,
          'Provisioning denied by Firebase security rules.',
        );
      }
      throw const DeviceProvisioningException(
        DeviceProvisioningErrorCode.networkError,
        'Failed to provision device. Please try again.',
      );
    }
  }

  Future<List<PhysicalDevice>> fetchAllProvisionedDevices() async {
    await _requireAdminAndOnline();

    if (_fetchInventoryOverride != null) {
      final list = List<PhysicalDevice>.from(await _fetchInventoryOverride());
      list.sort((a, b) => (b.createdAt ?? 0).compareTo(a.createdAt ?? 0));
      return list;
    }

    if (_useLocalDebugStore) {
      final list = List<PhysicalDevice>.from(_registryService.demoDevices);
      list.sort((a, b) => (b.createdAt ?? 0).compareTo(a.createdAt ?? 0));
      return list;
    }

    try {
      final snap = await _readSnapshot(
        'device_registry',
        timeout: const Duration(seconds: 15),
      );
      if (!snap.exists || snap.value is! Map) {
        return <PhysicalDevice>[];
      }
      final raw = snap.value as Map;
      final devices = <PhysicalDevice>[];
      for (final entry in raw.entries) {
        if (entry.value is Map) {
          devices.add(
            PhysicalDevice.fromMap(
              entry.key.toString(),
              (entry.value as Map).cast<dynamic, dynamic>(),
            ),
          );
        }
      }
      devices.sort((a, b) => (b.createdAt ?? 0).compareTo(a.createdAt ?? 0));
      return devices;
    } on FirebaseException catch (e) {
      if (e.code.toLowerCase() == 'permission-denied') {
        throw const DeviceProvisioningException(
          DeviceProvisioningErrorCode.unauthorized,
          'Administrator access denied by Firebase rules.',
        );
      }
      throw const DeviceProvisioningException(
        DeviceProvisioningErrorCode.networkError,
        'Unable to load device inventory.',
      );
    } catch (_) {
      throw const DeviceProvisioningException(
        DeviceProvisioningErrorCode.networkError,
        'Unable to load device inventory.',
      );
    }
  }

  /// Updates administrative lifecycle status (`disabled`, `revoked`, or
  /// re-enabling an unclaimed `disabled` device to `unclaimed`).
  ///
  /// Ownership (`ownerHouseId`) can NEVER be transferred or overwritten here.
  Future<PhysicalDevice> updateDeviceStatus({
    required PhysicalDevice device,
    required DeviceClaimStatus targetStatus,
  }) async {
    await _requireAdminAndOnline();

    if (targetStatus != DeviceClaimStatus.disabled &&
        targetStatus != DeviceClaimStatus.revoked &&
        targetStatus != DeviceClaimStatus.unclaimed) {
      throw const DeviceProvisioningException(
        DeviceProvisioningErrorCode.invalidStateTransition,
        'Unsupported administrative status transition.',
      );
    }

    if (device.claimStatus == DeviceClaimStatus.revoked) {
      throw const DeviceProvisioningException(
        DeviceProvisioningErrorCode.invalidStateTransition,
        'Revoked devices cannot be re-enabled.',
      );
    }

    if (targetStatus == DeviceClaimStatus.unclaimed) {
      if (device.claimStatus != DeviceClaimStatus.disabled ||
          (device.ownerHouseId != null && device.ownerHouseId!.isNotEmpty)) {
        throw const DeviceProvisioningException(
          DeviceProvisioningErrorCode.invalidStateTransition,
          'Only disabled unclaimed devices can be re-enabled to unclaimed.',
        );
      }
    }

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final updated = device.copyWith(
      claimStatus: targetStatus,
      updatedAt: nowMs,
      disabledAt: targetStatus == DeviceClaimStatus.disabled ? nowMs : null,
      clearDisabledAt: targetStatus == DeviceClaimStatus.unclaimed,
      revokedAt: targetStatus == DeviceClaimStatus.revoked ? nowMs : null,
    );

    if (_useLocalDebugStore && _statusUpdateOverride == null) {
      _registryService.updateDemoProvisionedDevice(
        updated,
        revokeToken: targetStatus == DeviceClaimStatus.revoked ? true : null,
      );
      return updated;
    }

    final updates = <String, Object?>{
      'device_registry/${device.deviceId}/claimStatus': targetStatus.wireValue,
      'device_registry/${device.deviceId}/updatedAt': nowMs,
      if (targetStatus == DeviceClaimStatus.disabled)
        'device_registry/${device.deviceId}/disabledAt': nowMs,
      if (targetStatus == DeviceClaimStatus.unclaimed)
        'device_registry/${device.deviceId}/disabledAt': null,
      if (targetStatus == DeviceClaimStatus.revoked) ...<String, Object?>{
        'device_registry/${device.deviceId}/revokedAt': nowMs,
        'device_secrets/${device.deviceId}/claimTokenRevoked': true,
      },
    };

    try {
      if (_statusUpdateOverride != null) {
        await _statusUpdateOverride(device.deviceId, updates);
      } else {
        await _db.ref().update(updates).timeout(const Duration(seconds: 12));
      }
      return updated;
    } catch (_) {
      throw const DeviceProvisioningException(
        DeviceProvisioningErrorCode.networkError,
        'Failed to update device status.',
      );
    }
  }

  /// Edits eligible device metadata and gang specifications in-place while
  /// preserving `deviceId`, `claimStatus`, `ownerHouseId`, and the existing
  /// QR `claimTokenHash` credential.
  Future<PhysicalDevice> updateProvisionedDevice({
    required PhysicalDevice existing,
    required String inventoryLabel,
    required ScaleDeviceType deviceType,
    String? hardwareModel,
    String hardwareVersion = '1.0',
    required String serialNumber,
    required int gangCount,
    String? firmwareVersion,
    String? hardwareNotes,
    DeviceCapabilities? capabilities,
    required Map<String, GangSpec> gangSpecs,
    bool requireSensorUids = false,
  }) async {
    await _requireAdminAndOnline();

    if (existing.claimStatus == DeviceClaimStatus.revoked) {
      throw const DeviceProvisioningException(
        DeviceProvisioningErrorCode.invalidStateTransition,
        'Revoked devices cannot be edited.',
      );
    }

    final cleanSerial = serialNumber.trim();
    final cleanVersion = hardwareVersion.trim().isEmpty
        ? '1.0'
        : hardwareVersion.trim();
    final cleanLabel = inventoryLabel.trim();
    final cleanFirmware = firmwareVersion?.trim();
    final cleanNotes = hardwareNotes?.trim();

    if (cleanSerial.isEmpty ||
        deviceType == ScaleDeviceType.unknown ||
        gangCount < 1 ||
        gangCount > 3 ||
        gangSpecs.length != gangCount) {
      throw const DeviceProvisioningException(
        DeviceProvisioningErrorCode.invalidInput,
        'Valid device type, serial number, and 1–3 gang specs are required.',
      );
    }

    final resolvedModel = existing.claimStatus == DeviceClaimStatus.claimed
        ? existing.hardwareModel
        : ((hardwareModel != null && hardwareModel.trim().isNotEmpty)
              ? hardwareModel.trim()
              : DeviceCapabilityResolver.defaultHardwareModel(
                  deviceType,
                  gangCount,
                ));
    final resolvedCapabilities = DeviceCapabilityResolver.resolveCapabilities(
      deviceType,
    );
    final normalizedGangSpecs = DeviceCapabilityResolver.normalizeGangSpecs(
      deviceType: deviceType,
      gangSpecs: gangSpecs,
    );

    final oldNormalizedSerial = normalizeSerial(existing.serialNumber);
    final newNormalizedSerial = normalizeSerial(cleanSerial);
    if (newNormalizedSerial.length < 3) {
      throw const DeviceProvisioningException(
        DeviceProvisioningErrorCode.invalidInput,
        'Serial number must be at least 3 valid characters.',
      );
    }

    if (existing.claimStatus == DeviceClaimStatus.claimed) {
      final keysMatch =
          normalizedGangSpecs.length == existing.gangSpecs.length &&
          normalizedGangSpecs.keys.every(existing.gangSpecs.containsKey);
      var gangStructureMatches = keysMatch;
      if (gangStructureMatches) {
        for (final entry in existing.gangSpecs.entries) {
          final nextSpec = normalizedGangSpecs[entry.key];
          if (nextSpec == null ||
              nextSpec.gangNumber != entry.value.gangNumber ||
              nextSpec.hasRelay != entry.value.hasRelay) {
            gangStructureMatches = false;
            break;
          }
        }
      }
      if (deviceType != existing.deviceType ||
          gangCount != existing.gangCount ||
          cleanSerial != existing.serialNumber.trim() ||
          !gangStructureMatches) {
        throw const DeviceProvisioningException(
          DeviceProvisioningErrorCode.invalidStateTransition,
          'Protected hardware fields (device type, serial number, gang count, and relay structure) cannot be modified on a claimed device.',
        );
      }
    }

    await _validateSensorUids(
      gangSpecs: normalizedGangSpecs,
      parentSerialNormalized: newNormalizedSerial,
      requireSensorUids: requireSensorUids,
      excludeDeviceId: existing.deviceId,
    );

    if (newNormalizedSerial != oldNormalizedSerial &&
        await _serialExists(newNormalizedSerial)) {
      throw DeviceProvisioningException(
        DeviceProvisioningErrorCode.duplicateSerialNumber,
        'Serial number $cleanSerial is already provisioned.',
      );
    }

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final updated = PhysicalDevice(
      deviceId: existing.deviceId,
      serialNumber: cleanSerial,
      deviceType: deviceType,
      hardwareModel: resolvedModel,
      hardwareVersion: cleanVersion,
      gangCount: gangCount,
      claimStatus: existing.claimStatus,
      ownerHouseId: existing.ownerHouseId,
      claimedAt: existing.claimedAt,
      createdAt: existing.createdAt,
      inventoryLabel: cleanLabel.isNotEmpty ? cleanLabel : null,
      firmwareVersion: (cleanFirmware != null && cleanFirmware.isNotEmpty)
          ? cleanFirmware
          : null,
      hardwareNotes: (cleanNotes != null && cleanNotes.isNotEmpty)
          ? cleanNotes
          : null,
      provisionedBy: existing.provisionedBy,
      updatedAt: nowMs,
      disabledAt: existing.disabledAt,
      revokedAt: existing.revokedAt,
      capabilities: resolvedCapabilities,
      gangSpecs: normalizedGangSpecs,
    );

    if (!updated.hasValidMetadata) {
      throw const DeviceProvisioningException(
        DeviceProvisioningErrorCode.invalidInput,
        'Physical gang configuration does not match gang count.',
      );
    }

    if (_useLocalDebugStore && _editUpdateOverride == null) {
      _registryService.updateDemoDeviceMetadata(
        updated: updated,
        oldNormalizedSerial: oldNormalizedSerial,
        newNormalizedSerial: newNormalizedSerial,
      );
      return updated;
    }

    final updates = <String, Object?>{
      'device_registry/${existing.deviceId}': updated.toMap(),
      if (newNormalizedSerial != oldNormalizedSerial) ...<String, Object?>{
        'device_serials/$oldNormalizedSerial': null,
        'device_serials/$newNormalizedSerial': existing.deviceId,
      },
    };

    try {
      await _ensureDbOnline();
      if (_editUpdateOverride != null) {
        await _editUpdateOverride(updates);
      } else {
        await _db.ref().update(updates).timeout(const Duration(seconds: 15));
      }
      return updated;
    } on DeviceProvisioningException {
      rethrow;
    } catch (e) {
      final lower = e.toString().toLowerCase();
      if (lower.contains('permission-denied') ||
          lower.contains('permission_denied')) {
        throw const DeviceProvisioningException(
          DeviceProvisioningErrorCode.unauthorized,
          'Update denied by Firebase security rules.',
        );
      }
      throw const DeviceProvisioningException(
        DeviceProvisioningErrorCode.networkError,
        'Failed to update device metadata.',
      );
    }
  }

  /// Safely deletes an eligible unclaimed provisioning record and invalidates
  /// its claim credential (`claimTokenRevoked = true`).
  Future<void> deleteProvisionedDevice(PhysicalDevice device) async {
    await _requireAdminAndOnline();

    if (device.claimStatus == DeviceClaimStatus.claimed ||
        (device.ownerHouseId != null && device.ownerHouseId!.isNotEmpty)) {
      throw const DeviceProvisioningException(
        DeviceProvisioningErrorCode.invalidStateTransition,
        'Claimed devices cannot be deleted.',
      );
    }

    final normalizedSerial = normalizeSerial(device.serialNumber);

    if (_useLocalDebugStore && _deleteUpdateOverride == null) {
      _registryService.deleteDemoUnclaimedDevice(
        deviceId: device.deviceId,
        normalizedSerial: normalizedSerial,
      );
      return;
    }

    final updates = <String, Object?>{
      'device_registry/${device.deviceId}': null,
      'device_serials/$normalizedSerial': null,
      'device_secrets/${device.deviceId}/claimTokenRevoked': true,
    };

    try {
      if (_deleteUpdateOverride != null) {
        await _deleteUpdateOverride(updates);
      } else {
        await _db.ref().update(updates).timeout(const Duration(seconds: 15));
      }
    } on DeviceProvisioningException {
      rethrow;
    } catch (e) {
      final lower = e.toString().toLowerCase();
      if (lower.contains('permission-denied') ||
          lower.contains('permission_denied')) {
        throw const DeviceProvisioningException(
          DeviceProvisioningErrorCode.unauthorized,
          'Deletion denied by Firebase security rules.',
        );
      }
      throw const DeviceProvisioningException(
        DeviceProvisioningErrorCode.networkError,
        'Failed to delete provisioned device.',
      );
    }
  }

  bool _isPermissionError(Object error) {
    final code = error is FirebaseException ? error.code.toLowerCase() : '';
    final msg = error.toString().toLowerCase();
    return code == 'permission-denied' ||
        code == 'permission_denied' ||
        msg.contains('permission-denied') ||
        msg.contains('permission_denied') ||
        msg.contains('permission denied') ||
        msg.contains('does not have permission');
  }

  Future<DataSnapshot> _readSnapshot(
    String path, {
    Duration timeout = const Duration(seconds: 10),
  }) async {
    await _ensureDbOnline();
    try {
      return await _db.ref(path).get().timeout(timeout);
    } catch (e) {
      if (_isPermissionError(e)) {
        rethrow;
      }
      final code = e is FirebaseException ? e.code : e.runtimeType.toString();
      _log(
        '[DeviceProvisioning] .get() failed path=$path type=${e.runtimeType} code=$code -> falling back to .once()',
      );
      final event = await _db.ref(path).once().timeout(timeout);
      return event.snapshot;
    }
  }

  Future<void> _validateSensorUids({
    required Map<String, GangSpec> gangSpecs,
    required String parentSerialNormalized,
    required bool requireSensorUids,
    String? excludeDeviceId,
  }) async {
    final sorted = gangSpecs.values.toList()
      ..sort((a, b) => a.gangNumber.compareTo(b.gangNumber));
    final seenInDevice = <String>{};
    final toCheckGlobal = <({String raw, String normalized})>[];

    for (final spec in sorted) {
      final raw = spec.monitoringSerialNumber?.trim() ?? '';
      if (raw.isEmpty) {
        if (requireSensorUids) {
          throw DeviceProvisioningException(
            DeviceProvisioningErrorCode.invalidInput,
            'Gang ${spec.gangNumber} Sensor UID is required.',
          );
        }
        continue;
      }
      final normalized = normalizeSensorUid(raw);
      if (normalized.length < 3) {
        throw DeviceProvisioningException(
          DeviceProvisioningErrorCode.invalidInput,
          'Gang ${spec.gangNumber} Sensor UID must be at least 3 valid characters.',
        );
      }
      if (normalized == parentSerialNormalized) {
        throw DeviceProvisioningException(
          DeviceProvisioningErrorCode.invalidInput,
          'Gang ${spec.gangNumber} Sensor UID cannot match the parent Serial Number / Device UID.',
        );
      }
      if (!seenInDevice.add(normalized)) {
        throw DeviceProvisioningException(
          DeviceProvisioningErrorCode.duplicateSensorUid,
          'Duplicate Sensor UID "$raw" across gangs on this device.',
        );
      }
      toCheckGlobal.add((raw: raw, normalized: normalized));
    }

    if (toCheckGlobal.isEmpty) return;

    if (_sensorUidExistsOverride != null) {
      for (final entry in toCheckGlobal) {
        if (await _sensorUidExistsOverride(
          entry.normalized,
          excludeDeviceId: excludeDeviceId,
        )) {
          throw DeviceProvisioningException(
            DeviceProvisioningErrorCode.duplicateSensorUid,
            'Sensor UID ${entry.raw} is already assigned to another device.',
          );
        }
      }
      return;
    }

    final existingDevices = await _loadDevicesForSensorUniquenessCheck();
    for (final existing in existingDevices) {
      if (excludeDeviceId != null && existing.deviceId == excludeDeviceId) {
        continue;
      }
      for (final existingSpec in existing.gangSpecs.values) {
        final existingRaw = existingSpec.monitoringSerialNumber?.trim() ?? '';
        if (existingRaw.isEmpty) continue;
        final existingNorm = normalizeSensorUid(existingRaw);
        for (final entry in toCheckGlobal) {
          if (entry.normalized == existingNorm) {
            throw DeviceProvisioningException(
              DeviceProvisioningErrorCode.duplicateSensorUid,
              'Sensor UID ${entry.raw} is already assigned to another device.',
            );
          }
        }
      }
    }
  }

  Future<List<PhysicalDevice>> _loadDevicesForSensorUniquenessCheck() async {
    if (_fetchInventoryOverride != null) {
      return _fetchInventoryOverride();
    }
    if (_useLocalDebugStore && _atomicProvisionUpdateOverride == null) {
      return _registryService.demoDevices;
    }
    if (_atomicProvisionUpdateOverride != null || _editUpdateOverride != null) {
      return const <PhysicalDevice>[];
    }
    try {
      final snap = await _readSnapshot(
        'device_registry',
        timeout: const Duration(seconds: 10),
      );
      if (!snap.exists || snap.value is! Map) {
        return const <PhysicalDevice>[];
      }
      final raw = snap.value as Map;
      final out = <PhysicalDevice>[];
      for (final entry in raw.entries) {
        if (entry.value is Map) {
          out.add(
            PhysicalDevice.fromMap(
              entry.key.toString(),
              (entry.value as Map).cast<dynamic, dynamic>(),
            ),
          );
        }
      }
      return out;
    } catch (_) {
      return const <PhysicalDevice>[];
    }
  }

  Future<bool> _verifyDevicePersisted(String deviceId) async {
    if (_verifyPersistedOverride != null) {
      return _verifyPersistedOverride(deviceId);
    }
    if (_atomicProvisionUpdateOverride != null) {
      return true;
    }
    try {
      final snap = await _readSnapshot('device_registry/$deviceId');
      return snap.exists && snap.value is Map;
    } catch (e) {
      final code = e is FirebaseException ? e.code : 'none';
      _log(
        '[DeviceProvisioning] operation=verifyDevicePersisted path=device_registry/$deviceId deviceId=$deviceId type=${e.runtimeType} code=$code',
      );
      return false;
    }
  }

  Future<bool> _deviceExists(String deviceId) async {
    if (_deviceExistsOverride != null) {
      return _deviceExistsOverride(deviceId);
    }
    if (_useLocalDebugStore) {
      return _registryService.hasDemoDevice(deviceId);
    }
    final snap = await _readSnapshot('device_registry/$deviceId');
    return snap.exists;
  }

  Future<bool> _serialExists(String normalizedSerial) async {
    if (_serialExistsOverride != null) {
      return _serialExistsOverride(normalizedSerial);
    }
    if (_useLocalDebugStore) {
      return _registryService.hasDemoSerial(normalizedSerial);
    }
    final snap = await _readSnapshot('device_serials/$normalizedSerial');
    return snap.exists;
  }
}
