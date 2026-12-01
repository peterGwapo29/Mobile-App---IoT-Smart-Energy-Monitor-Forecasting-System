import 'dart:convert';

/// Distinguishes the provenance of data surfaced to providers and UI.
enum DataOrigin { demo, localCache, firebaseSynced }

/// High-level connectivity and synchronization state exposed to the app.
enum AppSyncState { online, offline, syncing, syncError, demoMode }

/// Supported offline-queueable operations.
///
/// Ownership and claiming remain Firebase-authoritative (Phase 3) and are
/// intentionally excluded from offline queueing.
enum SyncOperationType {
  roomUpsert,
  roomDelete,
  householdDeviceUpdate,
  gangConfigUpdate,
  relayCommand;

  static SyncOperationType fromString(String raw) {
    switch (raw.trim()) {
      case 'room_upsert':
        return SyncOperationType.roomUpsert;
      case 'room_delete':
        return SyncOperationType.roomDelete;
      case 'household_device_update':
        return SyncOperationType.householdDeviceUpdate;
      case 'gang_config_update':
        return SyncOperationType.gangConfigUpdate;
      case 'relay_command':
        return SyncOperationType.relayCommand;
      default:
        throw ArgumentError('Unsupported sync operation type: $raw');
    }
  }

  String get wireValue {
    switch (this) {
      case SyncOperationType.roomUpsert:
        return 'room_upsert';
      case SyncOperationType.roomDelete:
        return 'room_delete';
      case SyncOperationType.householdDeviceUpdate:
        return 'household_device_update';
      case SyncOperationType.gangConfigUpdate:
        return 'gang_config_update';
      case SyncOperationType.relayCommand:
        return 'relay_command';
    }
  }
}

enum SyncOperationStatus {
  pending,
  inProgress,
  completed,
  failed,
  permanentError;

  static SyncOperationStatus fromString(String raw) {
    switch (raw.trim()) {
      case 'pending':
        return SyncOperationStatus.pending;
      case 'in_progress':
        return SyncOperationStatus.inProgress;
      case 'completed':
        return SyncOperationStatus.completed;
      case 'failed':
        return SyncOperationStatus.failed;
      case 'permanent_error':
        return SyncOperationStatus.permanentError;
      default:
        return SyncOperationStatus.pending;
    }
  }

  String get wireValue {
    switch (this) {
      case SyncOperationStatus.pending:
        return 'pending';
      case SyncOperationStatus.inProgress:
        return 'in_progress';
      case SyncOperationStatus.completed:
        return 'completed';
      case SyncOperationStatus.failed:
        return 'failed';
      case SyncOperationStatus.permanentError:
        return 'permanent_error';
    }
  }
}

/// Persistent SQLite record in `sync_queue`.
class SyncQueueItem {
  const SyncQueueItem({
    this.id,
    required this.operationType,
    required this.entityType,
    required this.entityId,
    required this.householdId,
    required this.payload,
    this.status = SyncOperationStatus.pending,
    this.retryCount = 0,
    required this.createdAt,
    required this.updatedAt,
    this.lastError,
    required this.idempotencyKey,
  });

  final int? id;
  final SyncOperationType operationType;
  final String entityType;
  final String entityId;
  final String householdId;
  final Map<String, dynamic> payload;
  final SyncOperationStatus status;
  final int retryCount;
  final int createdAt;
  final int updatedAt;
  final String? lastError;
  final String idempotencyKey;

  Map<String, Object?> toDbMap() => <String, Object?>{
    if (id != null) 'id': id,
    'operation_type': operationType.wireValue,
    'entity_type': entityType,
    'entity_id': entityId,
    'household_id': householdId,
    'payload': jsonEncode(payload),
    'status': status.wireValue,
    'retry_count': retryCount,
    'created_at': createdAt,
    'updated_at': updatedAt,
    'last_error': lastError,
    'idempotency_key': idempotencyKey,
  };

  factory SyncQueueItem.fromDbMap(Map<String, Object?> map) {
    final rawPayload = map['payload']?.toString() ?? '{}';
    final decoded = jsonDecode(rawPayload);
    final payloadMap = decoded is Map
        ? decoded.map((k, v) => MapEntry(k.toString(), v))
        : <String, dynamic>{};

    return SyncQueueItem(
      id: (map['id'] as num?)?.toInt(),
      operationType: SyncOperationType.fromString(
        (map['operation_type'] ?? '').toString(),
      ),
      entityType: (map['entity_type'] ?? '').toString(),
      entityId: (map['entity_id'] ?? '').toString(),
      householdId: (map['household_id'] ?? '').toString(),
      payload: payloadMap,
      status: SyncOperationStatus.fromString(
        (map['status'] ?? 'pending').toString(),
      ),
      retryCount: ((map['retry_count'] ?? 0) as num).toInt(),
      createdAt: ((map['created_at'] ?? 0) as num).toInt(),
      updatedAt: ((map['updated_at'] ?? 0) as num).toInt(),
      lastError: map['last_error']?.toString(),
      idempotencyKey: (map['idempotency_key'] ?? '').toString(),
    );
  }

  SyncQueueItem copyWith({
    int? id,
    SyncOperationType? operationType,
    String? entityType,
    String? entityId,
    String? householdId,
    Map<String, dynamic>? payload,
    SyncOperationStatus? status,
    int? retryCount,
    int? createdAt,
    int? updatedAt,
    String? lastError,
    String? idempotencyKey,
  }) {
    return SyncQueueItem(
      id: id ?? this.id,
      operationType: operationType ?? this.operationType,
      entityType: entityType ?? this.entityType,
      entityId: entityId ?? this.entityId,
      householdId: householdId ?? this.householdId,
      payload: payload ?? this.payload,
      status: status ?? this.status,
      retryCount: retryCount ?? this.retryCount,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      lastError: lastError ?? this.lastError,
      idempotencyKey: idempotencyKey ?? this.idempotencyKey,
    );
  }
}

/// Immutable status snapshot exposed by [SyncManager] and [SyncStatusProvider].
class SyncStatusSnapshot {
  const SyncStatusSnapshot({
    required this.state,
    required this.isNetworkOnline,
    required this.isFirebaseReachable,
    required this.pendingCount,
    required this.failedCount,
    this.lastSyncedAt,
    this.lastError,
    required this.dataOrigin,
  });

  final AppSyncState state;
  final bool isNetworkOnline;
  final bool isFirebaseReachable;
  final int pendingCount;
  final int failedCount;
  final DateTime? lastSyncedAt;
  final String? lastError;
  final DataOrigin dataOrigin;

  SyncStatusSnapshot copyWith({
    AppSyncState? state,
    bool? isNetworkOnline,
    bool? isFirebaseReachable,
    int? pendingCount,
    int? failedCount,
    DateTime? lastSyncedAt,
    String? lastError,
    bool clearLastError = false,
    DataOrigin? dataOrigin,
  }) {
    return SyncStatusSnapshot(
      state: state ?? this.state,
      isNetworkOnline: isNetworkOnline ?? this.isNetworkOnline,
      isFirebaseReachable: isFirebaseReachable ?? this.isFirebaseReachable,
      pendingCount: pendingCount ?? this.pendingCount,
      failedCount: failedCount ?? this.failedCount,
      lastSyncedAt: lastSyncedAt ?? this.lastSyncedAt,
      lastError: clearLastError ? null : (lastError ?? this.lastError),
      dataOrigin: dataOrigin ?? this.dataOrigin,
    );
  }
}
