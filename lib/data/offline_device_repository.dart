import 'dart:async';

import '../models/household_device_model.dart';
import '../models/pending_registration_model.dart';
import '../models/physical_device_model.dart';
import '../models/qr_payload_model.dart';
import '../models/room_model.dart';
import '../models/sync_queue_item.dart';
import '../services/claim_token_hasher.dart';
import '../services/connectivity_service.dart';
import '../services/device_registry_service.dart';
import '../services/room_service.dart';
import '../services/sync_manager.dart';
import 'local_device_dao.dart';

/// Offline-first repository coordinating local SQLite persistence ([LocalDeviceDao]),
/// Firebase RTDB services ([DeviceRegistryService], [RoomService]),
/// connectivity state, and [SyncManager].
class OfflineDeviceRepository {
  OfflineDeviceRepository({
    required LocalDeviceDao dao,
    required DeviceRegistryService registryService,
    required RoomService roomService,
    required ConnectivityService connectivity,
    required SyncManager syncManager,
    required this.firebaseEnabled,
    Stream<List<RoomModel>> Function(String houseId)? watchRoomsRemoteOverride,
    Stream<Map<String, HouseholdDevice>> Function(String houseId)?
    watchHouseholdDevicesRemoteOverride,
    Future<void> Function(String houseId, RoomModel room)?
    upsertRoomRemoteOverride,
    Future<void> Function(String houseId, String roomId)?
    deleteRoomRemoteOverride,
    Future<void> Function(String houseId, HouseholdDevice assignment)?
    updateDeviceRemoteOverride,
  }) : _dao = dao,
       _registryService = registryService,
       _roomService = roomService,
       _connectivity = connectivity,
       _syncManager = syncManager,
       _watchRoomsRemoteOverride = watchRoomsRemoteOverride,
       _watchHouseholdDevicesRemoteOverride =
           watchHouseholdDevicesRemoteOverride,
       _upsertRoomRemoteOverride = upsertRoomRemoteOverride,
       _deleteRoomRemoteOverride = deleteRoomRemoteOverride,
       _updateDeviceRemoteOverride = updateDeviceRemoteOverride;

  final LocalDeviceDao _dao;
  final DeviceRegistryService _registryService;
  final RoomService _roomService;
  final ConnectivityService _connectivity;
  final SyncManager _syncManager;
  final bool firebaseEnabled;

  final Stream<List<RoomModel>> Function(String houseId)?
  _watchRoomsRemoteOverride;
  final Stream<Map<String, HouseholdDevice>> Function(String houseId)?
  _watchHouseholdDevicesRemoteOverride;
  final Future<void> Function(String houseId, RoomModel room)?
  _upsertRoomRemoteOverride;
  final Future<void> Function(String houseId, String roomId)?
  _deleteRoomRemoteOverride;
  final Future<void> Function(String houseId, HouseholdDevice assignment)?
  _updateDeviceRemoteOverride;

  bool get isNetworkOnline => _connectivity.isNetworkOnline;

  // ---------------------------------------------------------------------------
  // Cache hydration helpers
  // ---------------------------------------------------------------------------

  Future<List<RoomModel>> loadCachedRooms(String houseId) {
    if (!firebaseEnabled) return Future<List<RoomModel>>.value(<RoomModel>[]);
    return _dao.getRooms(houseId);
  }

  Future<List<RegisteredDeviceView>> loadCachedDevices(String houseId) {
    if (!firebaseEnabled) {
      return Future<List<RegisteredDeviceView>>.value(<RegisteredDeviceView>[]);
    }
    return _dao.getHouseholdDevices(houseId);
  }

  Future<void> cachePhysicalDevice(PhysicalDevice device) async {
    if (!firebaseEnabled) return;
    await _dao.upsertPhysicalDevice(
      device,
      syncedAt: DateTime.now().millisecondsSinceEpoch,
    );
  }

  Future<void> cacheDeviceRuntime(DeviceRuntime runtime) async {
    if (!firebaseEnabled) return;
    await _dao.upsertDeviceRuntime(
      runtime,
      syncedAt: DateTime.now().millisecondsSinceEpoch,
    );
  }

  // ---------------------------------------------------------------------------
  // Offline-first streams (SQLite first -> Firebase reconciliation)
  // ---------------------------------------------------------------------------

  Stream<List<RoomModel>> watchRooms(String houseId) {
    if (!firebaseEnabled) {
      return _roomService.watchRooms(houseId);
    }

    late StreamController<List<RoomModel>> controller;
    StreamSubscription<List<RoomModel>>? remoteSub;

    controller = StreamController<List<RoomModel>>(
      onListen: () async {
        final cached = await _dao.getRooms(houseId);
        if (!controller.isClosed) {
          controller.add(cached);
        }

        final remoteStream = _watchRoomsRemoteOverride != null
            ? _watchRoomsRemoteOverride(houseId)
            : _roomService.watchRooms(houseId);

        remoteSub = remoteStream.listen(
          (remoteRooms) async {
            await _reconcileRemoteRooms(houseId, remoteRooms);
            _syncManager.recordRemoteSuccess();
            final reconciled = await _dao.getRooms(houseId);
            if (!controller.isClosed) {
              controller.add(reconciled);
            }
          },
          onError: (Object error) async {
            _syncManager.recordRemoteFailure(error.toString());
            final fallback = await _dao.getRooms(houseId);
            if (!controller.isClosed) {
              controller.add(fallback);
            }
          },
        );
      },
      onCancel: () async {
        await remoteSub?.cancel();
      },
    );

    return controller.stream;
  }

  Future<void> _reconcileRemoteRooms(
    String houseId,
    List<RoomModel> remoteRooms,
  ) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final remoteIds = remoteRooms.map((r) => r.roomId).toSet();
    final localRooms = await _dao.getRooms(houseId);

    for (final local in localRooms) {
      if (!remoteIds.contains(local.roomId)) {
        final hasPending = await _dao.hasActivePendingOperation(
          householdId: houseId,
          entityType: 'room',
          entityId: local.roomId,
        );
        if (!hasPending) {
          await _dao.deleteRoom(houseId, local.roomId);
        }
      }
    }

    for (final remote in remoteRooms) {
      final hasPending = await _dao.hasActivePendingOperation(
        householdId: houseId,
        entityType: 'room',
        entityId: remote.roomId,
      );
      if (hasPending) {
        // Protect unsynchronized local edits/deletes from silent overwrite.
        continue;
      }
      await _dao.upsertRoom(
        houseId,
        remote,
        updatedAt: now,
        syncedAt: now,
        dataSource: 'firebase_synced',
      );
    }
  }

  Stream<Map<String, HouseholdDevice>> watchHouseholdDevices(String houseId) {
    if (!firebaseEnabled) {
      return _registryService.watchHouseholdDevices(houseId);
    }

    late StreamController<Map<String, HouseholdDevice>> controller;
    StreamSubscription<Map<String, HouseholdDevice>>? remoteSub;

    controller = StreamController<Map<String, HouseholdDevice>>(
      onListen: () async {
        final cachedViews = await _dao.getHouseholdDevices(houseId);
        if (!controller.isClosed) {
          controller.add(<String, HouseholdDevice>{
            for (final v in cachedViews) v.deviceId: v.assignment,
          });
        }

        final remoteStream = _watchHouseholdDevicesRemoteOverride != null
            ? _watchHouseholdDevicesRemoteOverride(houseId)
            : _registryService.watchHouseholdDevices(houseId);

        remoteSub = remoteStream.listen(
          (remoteDevices) async {
            await _reconcileRemoteHouseholdDevices(houseId, remoteDevices);
            _syncManager.recordRemoteSuccess();
            final reconciledViews = await _dao.getHouseholdDevices(houseId);
            if (!controller.isClosed) {
              controller.add(<String, HouseholdDevice>{
                for (final v in reconciledViews) v.deviceId: v.assignment,
              });
            }
          },
          onError: (Object error) async {
            _syncManager.recordRemoteFailure(error.toString());
            final fallbackViews = await _dao.getHouseholdDevices(houseId);
            if (!controller.isClosed) {
              controller.add(<String, HouseholdDevice>{
                for (final v in fallbackViews) v.deviceId: v.assignment,
              });
            }
          },
        );
      },
      onCancel: () async {
        await remoteSub?.cancel();
      },
    );

    return controller.stream;
  }

  Future<void> _reconcileRemoteHouseholdDevices(
    String houseId,
    Map<String, HouseholdDevice> remoteDevices,
  ) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final localViews = await _dao.getHouseholdDevices(houseId);

    for (final local in localViews) {
      if (!remoteDevices.containsKey(local.deviceId)) {
        final hasPending = await _dao.hasActivePendingOperation(
          householdId: houseId,
          entityType: 'household_device',
          entityId: local.deviceId,
        );
        if (!hasPending) {
          await _dao.deleteHouseholdDevice(houseId, local.deviceId);
        }
      }
    }

    for (final entry in remoteDevices.entries) {
      final hasPending = await _dao.hasActivePendingOperation(
        householdId: houseId,
        entityType: 'household_device',
        entityId: entry.key,
      );
      if (hasPending) {
        continue;
      }
      await _dao.upsertHouseholdDevice(
        houseId,
        entry.value,
        updatedAt: now,
        syncedAt: now,
        dataSource: 'firebase_synced',
      );
    }
  }

  Stream<PhysicalDevice?> watchPhysicalDevice(String deviceId) {
    if (!firebaseEnabled) {
      return _registryService.watchPhysicalDevice(deviceId);
    }
    return _registryService.watchPhysicalDevice(deviceId).asyncMap((
      device,
    ) async {
      if (device != null) {
        await cachePhysicalDevice(device);
      }
      return device;
    });
  }

  Stream<DeviceRuntime> watchDeviceRuntime(String deviceId) {
    if (!firebaseEnabled) {
      return _registryService.watchDeviceRuntime(deviceId);
    }
    return _registryService.watchDeviceRuntime(deviceId).asyncMap((
      runtime,
    ) async {
      await cacheDeviceRuntime(runtime);
      return runtime;
    });
  }

  // ---------------------------------------------------------------------------
  // Offline-capable local mutations (rooms & household device/gang labels)
  // ---------------------------------------------------------------------------

  Future<RoomModel> createRoom({
    required String houseId,
    required String name,
  }) async {
    if (!firebaseEnabled) {
      return _roomService.createRoom(houseId: houseId, name: name);
    }

    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError('Room name cannot be empty.');
    }

    final now = DateTime.now().millisecondsSinceEpoch;
    final slug = trimmed
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    final room = RoomModel(
      roomId: 'room_${slug.isEmpty ? 'custom' : slug}_$now',
      name: trimmed,
      createdAt: now,
    );

    await _upsertRoomOfflineFirst(houseId, room, now);
    return room;
  }

  Future<void> renameRoom({
    required String houseId,
    required String roomId,
    required String newName,
  }) async {
    if (!firebaseEnabled) {
      await _roomService.renameRoom(
        houseId: houseId,
        roomId: roomId,
        newName: newName,
      );
      return;
    }

    final trimmed = newName.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError('Room name cannot be empty.');
    }

    final now = DateTime.now().millisecondsSinceEpoch;
    final existing = await _dao.getRooms(houseId);
    var createdAt = now;
    for (final r in existing) {
      if (r.roomId == roomId) {
        createdAt = r.createdAt;
        break;
      }
    }

    final updated = RoomModel(
      roomId: roomId,
      name: trimmed,
      createdAt: createdAt,
    );
    await _upsertRoomOfflineFirst(houseId, updated, now);
  }

  Future<void> _upsertRoomOfflineFirst(
    String houseId,
    RoomModel room,
    int now,
  ) async {
    await _dao.upsertRoom(
      houseId,
      room,
      updatedAt: now,
      dataSource: 'local_cache',
    );

    if (_connectivity.isNetworkOnline) {
      try {
        if (_upsertRoomRemoteOverride != null) {
          await _upsertRoomRemoteOverride(houseId, room);
        } else {
          await _roomService.upsertRoom(houseId: houseId, room: room);
        }
        await _dao.upsertRoom(
          houseId,
          room,
          updatedAt: now,
          syncedAt: DateTime.now().millisecondsSinceEpoch,
          dataSource: 'firebase_synced',
        );
        _syncManager.recordRemoteSuccess();
        return;
      } catch (e) {
        _syncManager.recordRemoteFailure(e.toString());
      }
    }

    await _dao.enqueueOrCoalesce(
      SyncQueueItem(
        operationType: SyncOperationType.roomUpsert,
        entityType: 'room',
        entityId: room.roomId,
        householdId: houseId,
        payload: room.toMap(),
        createdAt: now,
        updatedAt: now,
        idempotencyKey: 'room_upsert:$houseId:${room.roomId}',
      ),
    );
    await _syncManager.refreshStatus(origin: DataOrigin.localCache);
  }

  Future<void> deleteRoom({
    required String houseId,
    required String roomId,
  }) async {
    if (!firebaseEnabled) {
      await _roomService.deleteRoom(houseId: houseId, roomId: roomId);
      return;
    }

    final now = DateTime.now().millisecondsSinceEpoch;
    await _dao.deleteRoom(houseId, roomId);

    if (_connectivity.isNetworkOnline) {
      try {
        if (_deleteRoomRemoteOverride != null) {
          await _deleteRoomRemoteOverride(houseId, roomId);
        } else {
          await _roomService.deleteRoom(houseId: houseId, roomId: roomId);
        }
        _syncManager.recordRemoteSuccess();
        return;
      } catch (e) {
        _syncManager.recordRemoteFailure(e.toString());
      }
    }

    await _dao.enqueueOrCoalesce(
      SyncQueueItem(
        operationType: SyncOperationType.roomDelete,
        entityType: 'room',
        entityId: roomId,
        householdId: houseId,
        payload: <String, dynamic>{'roomId': roomId},
        createdAt: now,
        updatedAt: now,
        idempotencyKey: 'room_delete:$houseId:$roomId',
      ),
    );
    await _syncManager.refreshStatus(origin: DataOrigin.localCache);
  }

  Future<void> updateHouseholdDevice({
    required String houseId,
    required HouseholdDevice assignment,
  }) async {
    if (!firebaseEnabled) {
      await _registryService.updateHouseholdDevice(
        houseId: houseId,
        assignment: assignment,
      );
      return;
    }

    final now = DateTime.now().millisecondsSinceEpoch;
    await _dao.upsertHouseholdDevice(
      houseId,
      assignment,
      updatedAt: now,
      dataSource: 'local_cache',
    );

    if (_connectivity.isNetworkOnline) {
      try {
        if (_updateDeviceRemoteOverride != null) {
          await _updateDeviceRemoteOverride(houseId, assignment);
        } else {
          await _registryService.updateHouseholdDevice(
            houseId: houseId,
            assignment: assignment,
          );
        }
        await _dao.upsertHouseholdDevice(
          houseId,
          assignment,
          updatedAt: now,
          syncedAt: DateTime.now().millisecondsSinceEpoch,
          dataSource: 'firebase_synced',
        );
        _syncManager.recordRemoteSuccess();
        return;
      } catch (e) {
        _syncManager.recordRemoteFailure(e.toString());
      }
    }

    await _dao.enqueueOrCoalesce(
      SyncQueueItem(
        operationType: SyncOperationType.householdDeviceUpdate,
        entityType: 'household_device',
        entityId: assignment.deviceId,
        householdId: houseId,
        payload: assignment.toMap(),
        createdAt: now,
        updatedAt: now,
        idempotencyKey:
            'household_device_update:$houseId:${assignment.deviceId}',
      ),
    );
    await _syncManager.refreshStatus(origin: DataOrigin.localCache);
  }

  // ---------------------------------------------------------------------------
  // Firebase-authoritative device ownership operations (online-only)
  // ---------------------------------------------------------------------------

  Future<PhysicalDevice> fetchPhysicalDevice(String deviceId) async {
    final device = await _registryService.fetchPhysicalDevice(deviceId);
    await cachePhysicalDevice(device);
    return device;
  }

  void validateClaimEligibility({
    required PhysicalDevice device,
    required String houseId,
  }) {
    _registryService.validateClaimEligibility(device: device, houseId: houseId);
  }

  Future<void> claimAndRegisterDevice({
    required String houseId,
    required PhysicalDevice device,
    required HouseholdDevice assignment,
    String? claimTokenHash,
  }) async {
    await _registryService.claimAndRegisterDevice(
      houseId: houseId,
      device: device,
      assignment: assignment,
      claimTokenHash: claimTokenHash,
    );
    if (firebaseEnabled) {
      final now = DateTime.now().millisecondsSinceEpoch;
      await _dao.upsertPhysicalDevice(device, syncedAt: now);
      await _dao.upsertHouseholdDevice(
        houseId,
        assignment,
        updatedAt: now,
        syncedAt: now,
        dataSource: 'firebase_synced',
      );
      await _dao.deletePendingRegistration(houseId, device.deviceId);
      _syncManager.recordRemoteSuccess();
    }
  }

  /// Stores a non-authoritative offline QR scan intent in SQLite.
  ///
  /// Ownership is NEVER granted offline; the record must be revalidated
  /// online before claiming.
  Future<PendingRegistration> savePendingRegistration({
    required String houseId,
    required QrPayload payload,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final pending = PendingRegistration(
      householdId: houseId,
      deviceId: payload.deviceId,
      claimTokenHash: ClaimTokenHasher.hashToken(payload.claimToken),
      typeHint: payload.typeHint,
      status: PendingRegistrationStatus.pendingVerification,
      createdAt: now,
      updatedAt: now,
    );
    await _dao.upsertPendingRegistration(pending);
    return pending;
  }

  Future<List<PendingRegistration>> getPendingRegistrations(String houseId) {
    return _dao.getPendingRegistrations(houseId);
  }

  Future<void> clearPendingRegistration(String houseId, String deviceId) {
    return _dao.deletePendingRegistration(houseId, deviceId);
  }

  /// Revalidates a locally saved pending scan against the trusted Firebase
  /// registry once internet connectivity returns.
  Future<PhysicalDevice> revalidatePendingRegistration({
    required String houseId,
    required String deviceId,
  }) async {
    if (firebaseEnabled && !_connectivity.isNetworkOnline) {
      throw const DeviceRegistrationException(
        DeviceRegistrationErrorCode.offlinePending,
        'Pending Verification — Internet connection required to register this device.',
      );
    }

    try {
      final device = await _registryService.fetchPhysicalDevice(deviceId);
      _registryService.validateClaimEligibility(
        device: device,
        houseId: houseId,
      );
      return device;
    } on DeviceRegistrationException catch (e) {
      if (e.code == DeviceRegistrationErrorCode.alreadyClaimedBySelf) {
        await _dao.deletePendingRegistration(houseId, deviceId);
      } else {
        await _dao.updatePendingRegistrationStatus(
          householdId: houseId,
          deviceId: deviceId,
          status: PendingRegistrationStatus.failed,
          lastError: e.message,
        );
      }
      rethrow;
    }
  }

  Future<void> unregisterDevice({
    required String houseId,
    required String deviceId,
  }) async {
    await _registryService.unregisterDevice(
      houseId: houseId,
      deviceId: deviceId,
    );
    if (firebaseEnabled) {
      await _dao.deleteHouseholdDevice(houseId, deviceId);
      _syncManager.recordRemoteSuccess();
    }
  }
}
