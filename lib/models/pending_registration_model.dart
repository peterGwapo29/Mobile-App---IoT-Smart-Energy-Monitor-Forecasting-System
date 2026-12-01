import 'physical_device_model.dart';

enum PendingRegistrationStatus {
  pendingVerification,
  failed,
  completed;

  static PendingRegistrationStatus fromString(String? raw) {
    switch (raw?.trim()) {
      case 'pending_verification':
        return PendingRegistrationStatus.pendingVerification;
      case 'failed':
        return PendingRegistrationStatus.failed;
      case 'completed':
        return PendingRegistrationStatus.completed;
      default:
        return PendingRegistrationStatus.pendingVerification;
    }
  }

  String get wireValue {
    switch (this) {
      case PendingRegistrationStatus.pendingVerification:
        return 'pending_verification';
      case PendingRegistrationStatus.failed:
        return 'failed';
      case PendingRegistrationStatus.completed:
        return 'completed';
    }
  }
}

/// Non-authoritative local record for a QR code scanned while offline.
///
/// Stores only [claimTokenHash] (never plaintext [claimToken]) and cannot
/// grant device ownership until online verification succeeds.
class PendingRegistration {
  const PendingRegistration({
    this.id,
    required this.householdId,
    required this.deviceId,
    required this.claimTokenHash,
    this.typeHint = ScaleDeviceType.unknown,
    this.status = PendingRegistrationStatus.pendingVerification,
    required this.createdAt,
    required this.updatedAt,
    this.lastError,
  });

  final int? id;
  final String householdId;
  final String deviceId;
  final String claimTokenHash;
  final ScaleDeviceType typeHint;
  final PendingRegistrationStatus status;
  final int createdAt;
  final int updatedAt;
  final String? lastError;

  Map<String, Object?> toDbMap() => <String, Object?>{
    if (id != null) 'id': id,
    'household_id': householdId,
    'device_id': deviceId,
    'claim_token_hash': claimTokenHash,
    'type_hint': typeHint.wireValue,
    'status': status.wireValue,
    'created_at': createdAt,
    'updated_at': updatedAt,
    'last_error': lastError,
  };

  factory PendingRegistration.fromDbMap(Map<String, Object?> map) {
    return PendingRegistration(
      id: (map['id'] as num?)?.toInt(),
      householdId: (map['household_id'] ?? '').toString(),
      deviceId: (map['device_id'] ?? '').toString(),
      claimTokenHash: (map['claim_token_hash'] ?? '').toString(),
      typeHint: ScaleDeviceType.fromString(map['type_hint']?.toString()),
      status: PendingRegistrationStatus.fromString(map['status']?.toString()),
      createdAt: ((map['created_at'] as num?) ?? 0).toInt(),
      updatedAt: ((map['updated_at'] as num?) ?? 0).toInt(),
      lastError: map['last_error']?.toString(),
    );
  }
}
