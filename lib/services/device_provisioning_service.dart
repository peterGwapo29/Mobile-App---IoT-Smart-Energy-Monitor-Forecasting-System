import 'dart:async';
import 'dart:math';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_database/firebase_database.dart';

import '../models/device_capabilities_model.dart';
import '../models/gang_model.dart';
import '../models/physical_device_model.dart';
import '../models/provisioned_device_result.dart';
import 'admin_auth_service.dart';
import 'claim_token_hasher.dart';
import 'connectivity_service.dart';
import 'device_registry_service.dart';
import 'qr_payload_builder.dart';

enum DeviceProvisioningErrorCode {
  unauthorized,
  offlineNotAllowed,
  invalidInput,
  duplicateDeviceId,
  duplicateSerialNumber,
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
    Future<bool> Function(String deviceId)? deviceExistsOverride,
    Future<bool> Function(String normalizedSerial)? serialExistsOverride,
  }) : _adminAuth = adminAuth,
       _registryService = registryService,
       _connectivity = connectivity,
       _atomicProvisionUpdateOverride = atomicProvisionUpdateOverride,
       _fetchInventoryOverride = fetchInventoryOverride,
       _statusUpdateOverride = statusUpdateOverride,
       _deviceExistsOverride = deviceExistsOverride,
       _serialExistsOverride = serialExistsOverride;

  final AdminAuthService _adminAuth;
  final DeviceRegistryService _registryService;
  final ConnectivityService _connectivity;
  final bool firebaseEnabled;

  final Future<void> Function(Map<String, Object?> updates)?
  _atomicProvisionUpdateOverride;
  final Future<List<PhysicalDevice>> Function()? _fetchInventoryOverride;
  final Future<void> Function(String deviceId, Map<String, Object?> updates)?
  _statusUpdateOverride;
  final Future<bool> Function(String deviceId)? _deviceExistsOverride;
  final Future<bool> Function(String normalizedSerial)? _serialExistsOverride;

  FirebaseDatabase get _db => FirebaseDatabase.instance;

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

  Future<void> _requireAdminAndOnline() async {
    final isAdmin = await _adminAuth.isAuthorizedAdmin();
    if (!isAdmin) {
      throw const DeviceProvisioningException(
        DeviceProvisioningErrorCode.unauthorized,
        'Administrator authorization required.',
      );
    }
    if (firebaseEnabled && !_connectivity.isNetworkOnline) {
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
    required String hardwareModel,
    String hardwareVersion = '1.0',
    required String serialNumber,
    required int gangCount,
    String? firmwareVersion,
    String? hardwareNotes,
    required DeviceCapabilities capabilities,
    required Map<String, GangSpec> gangSpecs,
    Random? random,
  }) async {
    await _requireAdminAndOnline();

    final cleanModel = hardwareModel.trim();
    final cleanSerial = serialNumber.trim();
    final cleanVersion = hardwareVersion.trim().isEmpty
        ? '1.0'
        : hardwareVersion.trim();
    final cleanLabel = inventoryLabel.trim();
    final cleanFirmware = firmwareVersion?.trim();
    final cleanNotes = hardwareNotes?.trim();

    if (cleanModel.isEmpty ||
        cleanSerial.isEmpty ||
        deviceType == ScaleDeviceType.unknown ||
        gangCount < 1 ||
        gangSpecs.length != gangCount) {
      throw const DeviceProvisioningException(
        DeviceProvisioningErrorCode.invalidInput,
        'Complete hardware model, serial number, device type, and gang specs are required.',
      );
    }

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
      hardwareModel: cleanModel,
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
      capabilities: capabilities,
      gangSpecs: gangSpecs,
    );

    if (!device.hasValidMetadata) {
      throw const DeviceProvisioningException(
        DeviceProvisioningErrorCode.invalidInput,
        'Physical gang configuration does not match gang count.',
      );
    }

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

    if (!firebaseEnabled && _atomicProvisionUpdateOverride == null) {
      _registryService.registerDemoProvisionedDevice(
        device: device,
        claimTokenHash: claimTokenHash,
        normalizedSerial: normalizedSerial,
      );
      return ProvisionedDeviceResult(
        device: device,
        claimQrUri: claimQrUri,
        provisionedAt: DateTime.fromMillisecondsSinceEpoch(nowMs),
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
      if (_atomicProvisionUpdateOverride != null) {
        await _atomicProvisionUpdateOverride(updates);
      } else {
        await _db.ref().update(updates).timeout(const Duration(seconds: 15));
      }
      return ProvisionedDeviceResult(
        device: device,
        claimQrUri: claimQrUri,
        provisionedAt: DateTime.fromMillisecondsSinceEpoch(nowMs),
      );
    } on DeviceProvisioningException {
      rethrow;
    } on TimeoutException {
      throw const DeviceProvisioningException(
        DeviceProvisioningErrorCode.networkError,
        'Provisioning timed out. Check connection and try again.',
      );
    } catch (e) {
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

    if (!firebaseEnabled) {
      final list = List<PhysicalDevice>.from(_registryService.demoDevices);
      list.sort((a, b) => (b.createdAt ?? 0).compareTo(a.createdAt ?? 0));
      return list;
    }

    try {
      final snap = await _db
          .ref('device_registry')
          .get()
          .timeout(const Duration(seconds: 15));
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

    if (!firebaseEnabled && _statusUpdateOverride == null) {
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

  Future<bool> _deviceExists(String deviceId) async {
    if (_deviceExistsOverride != null) {
      return _deviceExistsOverride(deviceId);
    }
    if (!firebaseEnabled) {
      return _registryService.hasDemoDevice(deviceId);
    }
    final snap = await _db.ref('device_registry/$deviceId').get();
    return snap.exists;
  }

  Future<bool> _serialExists(String normalizedSerial) async {
    if (_serialExistsOverride != null) {
      return _serialExistsOverride(normalizedSerial);
    }
    if (!firebaseEnabled) {
      return _registryService.hasDemoSerial(normalizedSerial);
    }
    final snap = await _db.ref('device_serials/$normalizedSerial').get();
    return snap.exists;
  }
}
