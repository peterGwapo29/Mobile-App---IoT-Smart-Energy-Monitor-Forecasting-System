import 'dart:async';

import 'package:firebase_core/firebase_core.dart';

import '../data/local_device_dao.dart';
import '../models/gang_model.dart';
import '../models/household_device_model.dart';
import '../models/relay_command_model.dart';
import '../models/room_model.dart';
import '../models/sync_queue_item.dart';
import 'connectivity_service.dart';
import 'device_registry_service.dart';
import 'relay_control_service.dart';
import 'relay_routing_adapter.dart';
import 'room_service.dart';

/// Processes offline-queued changes when connectivity is available, prevents
/// concurrent sync passes, and classifies transient vs permanent errors.
class SyncManager {
  SyncManager({
    required LocalDeviceDao dao,
    required ConnectivityService connectivity,
    required DeviceRegistryService registryService,
    required RoomService roomService,
    required this.firebaseEnabled,
    RelayControlService? relayService,
    this.maxRetries = 5,
    Future<void> Function(SyncQueueItem item)? remoteExecutorOverride,
  }) : _dao = dao,
       _connectivity = connectivity,
       _registryService = registryService,
       _roomService = roomService,
       _relayService = relayService,
       _remoteExecutorOverride = remoteExecutorOverride {
    _currentStatus = SyncStatusSnapshot(
      state: firebaseEnabled ? AppSyncState.online : AppSyncState.demoMode,
      isNetworkOnline: true,
      isFirebaseReachable: firebaseEnabled,
      pendingCount: 0,
      failedCount: 0,
      dataOrigin: firebaseEnabled ? DataOrigin.localCache : DataOrigin.demo,
    );
  }

  final LocalDeviceDao _dao;
  final ConnectivityService _connectivity;
  final DeviceRegistryService _registryService;
  final RoomService _roomService;
  final RelayControlService? _relayService;
  final bool firebaseEnabled;
  final int maxRetries;
  final Future<void> Function(SyncQueueItem item)? _remoteExecutorOverride;

  final StreamController<SyncStatusSnapshot> _statusController =
      StreamController<SyncStatusSnapshot>.broadcast();
  StreamSubscription<bool>? _networkSub;

  late SyncStatusSnapshot _currentStatus;
  bool _initialized = false;
  bool _isSyncing = false;
  bool _rerunRequested = false;
  Completer<void>? _activeSyncCompleter;
  DateTime? _lastSyncedAt;
  String? _lastSyncError;
  DataOrigin _lastOrigin = DataOrigin.localCache;

  SyncStatusSnapshot get currentStatus => _currentStatus;
  Stream<SyncStatusSnapshot> get statusStream => _statusController.stream;
  bool get isSyncing => _isSyncing;

  Future<void> initialize() async {
    if (_initialized) return;
    _initialized = true;

    await _dao.resetInterruptedInProgress();
    await _connectivity.start();

    _networkSub = _connectivity.networkChanges.listen((isOnline) async {
      await refreshStatus();
      if (isOnline && firebaseEnabled) {
        await syncPendingOperations();
      }
    });

    await refreshStatus();
    if (_connectivity.isNetworkOnline && firebaseEnabled) {
      await syncPendingOperations();
    }
  }

  Future<void> refreshStatus({DataOrigin? origin}) async {
    if (origin != null) {
      _lastOrigin = origin;
    }

    if (!firebaseEnabled) {
      _emitStatus(
        SyncStatusSnapshot(
          state: AppSyncState.demoMode,
          isNetworkOnline: _connectivity.isNetworkOnline,
          isFirebaseReachable: false,
          pendingCount: 0,
          failedCount: 0,
          lastSyncedAt: _lastSyncedAt,
          dataOrigin: DataOrigin.demo,
        ),
      );
      return;
    }

    final counts = await _dao.getQueueCounts(maxRetries: maxRetries);
    final networkOnline = _connectivity.isNetworkOnline;
    final firebaseReachable = _connectivity.isFirebaseReachable;

    AppSyncState nextState;
    if (_isSyncing) {
      nextState = AppSyncState.syncing;
    } else if (!networkOnline) {
      nextState = AppSyncState.offline;
    } else if (!firebaseReachable ||
        counts.failed > 0 ||
        _lastSyncError != null) {
      nextState = AppSyncState.syncError;
    } else {
      nextState = AppSyncState.online;
    }

    _emitStatus(
      SyncStatusSnapshot(
        state: nextState,
        isNetworkOnline: networkOnline,
        isFirebaseReachable: firebaseReachable,
        pendingCount: counts.pending,
        failedCount: counts.failed,
        lastSyncedAt: _lastSyncedAt,
        lastError: _lastSyncError ?? _connectivity.lastReachabilityError,
        dataOrigin: _lastOrigin,
      ),
    );
  }

  void recordRemoteSuccess() {
    if (!firebaseEnabled) return;
    _connectivity.reportFirebaseSuccess();
    _lastSyncError = null;
    _lastSyncedAt = DateTime.now();
    _lastOrigin = DataOrigin.firebaseSynced;
    unawaited(refreshStatus());
  }

  void recordRemoteFailure(String error) {
    if (!firebaseEnabled) return;
    _connectivity.reportFirebaseFailure(error);
    _lastSyncError = error;
    unawaited(refreshStatus());
  }

  /// Flushes eligible queued operations in FIFO order.
  ///
  /// Concurrent calls coalesce safely instead of racing on the same queue rows.
  Future<void> syncPendingOperations() async {
    if (!firebaseEnabled) {
      await refreshStatus(origin: DataOrigin.demo);
      return;
    }

    if (!_connectivity.isNetworkOnline) {
      await refreshStatus(origin: DataOrigin.localCache);
      return;
    }

    if (_isSyncing) {
      _rerunRequested = true;
      return _activeSyncCompleter?.future ?? Future<void>.value();
    }

    _isSyncing = true;
    final completer = Completer<void>();
    _activeSyncCompleter = completer;
    await refreshStatus();

    try {
      do {
        _rerunRequested = false;
        final operations = await _dao.getEligibleOperations(
          maxRetries: maxRetries,
        );

        for (final op in operations) {
          if (!_connectivity.isNetworkOnline) break;
          final id = op.id;
          if (id == null) continue;

          await _dao.markInProgress(id);
          try {
            await _executeRemote(op);
            await _dao.markCompleted(id);
            _connectivity.reportFirebaseSuccess();
            _lastSyncError = null;
            _lastSyncedAt = DateTime.now();
            _lastOrigin = DataOrigin.firebaseSynced;
          } catch (e) {
            final permanent = _isPermanentError(e);
            final message = e.toString();
            await _dao.markFailed(id, message, permanent: permanent);
            _lastSyncError = message;
            if (!permanent) {
              _connectivity.reportFirebaseFailure(message);
              break;
            }
          }
        }
      } while (_rerunRequested && _connectivity.isNetworkOnline);
    } finally {
      _isSyncing = false;
      await refreshStatus();
      if (!completer.isCompleted) {
        completer.complete();
      }
      _activeSyncCompleter = null;
    }
  }

  Future<void> _executeRemote(SyncQueueItem item) async {
    if (_remoteExecutorOverride != null) {
      await _remoteExecutorOverride(item);
      return;
    }

    switch (item.operationType) {
      case SyncOperationType.roomUpsert:
        final room = RoomModel(
          roomId: item.entityId,
          name: (item.payload['name'] ?? '').toString(),
          createdAt: ((item.payload['createdAt'] ?? 0) as num).toInt(),
        );
        await _roomService.upsertRoom(houseId: item.householdId, room: room);
        await _dao.upsertRoom(
          item.householdId,
          room,
          updatedAt: item.updatedAt,
          syncedAt: DateTime.now().millisecondsSinceEpoch,
          dataSource: 'firebase_synced',
        );
      case SyncOperationType.roomDelete:
        await _roomService.deleteRoom(
          houseId: item.householdId,
          roomId: item.entityId,
        );
      case SyncOperationType.householdDeviceUpdate:
        final assignment = HouseholdDevice.fromMap(item.entityId, item.payload);
        await _registryService.updateHouseholdDevice(
          houseId: item.householdId,
          assignment: assignment,
        );
        await _dao.upsertHouseholdDevice(
          item.householdId,
          assignment,
          updatedAt: item.updatedAt,
          syncedAt: DateTime.now().millisecondsSinceEpoch,
          dataSource: 'firebase_synced',
        );
      case SyncOperationType.gangConfigUpdate:
        final deviceId = (item.payload['deviceId'] ?? '').toString();
        final gangMap = item.payload['gang'] is Map
            ? (item.payload['gang'] as Map).cast<dynamic, dynamic>()
            : item.payload;
        final gang = GangConfig.fromMap(item.entityId, gangMap);
        final existingViews = await _dao.getHouseholdDevices(item.householdId);
        HouseholdDevice? target;
        for (final view in existingViews) {
          if (view.deviceId == deviceId) {
            target = view.assignment;
            break;
          }
        }
        if (target == null) {
          throw ArgumentError(
            'Household device $deviceId not found for gang config update.',
          );
        }
        final updatedGangs = Map<String, GangConfig>.from(target.gangs)
          ..[gang.gangId] = gang;
        final updatedAssignment = target.copyWith(gangs: updatedGangs);
        await _registryService.updateHouseholdDevice(
          houseId: item.householdId,
          assignment: updatedAssignment,
        );
        await _dao.upsertHouseholdDevice(
          item.householdId,
          updatedAssignment,
          updatedAt: item.updatedAt,
          syncedAt: DateTime.now().millisecondsSinceEpoch,
          dataSource: 'firebase_synced',
        );
      case SyncOperationType.relayCommand:
        final relayService = _relayService;
        if (relayService == null) {
          throw StateError(
            'RelayControlService is not configured on SyncManager.',
          );
        }
        final queuedCmd = RelayCommand.fromMap(item.payload);
        final views = await _dao.getHouseholdDevices(item.householdId);
        RegisteredDeviceView? targetView;
        for (final view in views) {
          if (view.deviceId == queuedCmd.deviceId) {
            targetView = view;
            break;
          }
        }
        final validated = RelayRoutingAdapter.resolveAndValidateCommand(
          householdId: item.householdId,
          view: targetView,
          gangId: queuedCmd.gangId,
          desiredState: queuedCmd.desiredState,
          legacyPathOverride: queuedCmd.isLegacyRoute
              ? queuedCmd.resolvedPath
              : null,
          origin: RelayCommandOrigin.syncReplay,
          timestampMs: queuedCmd.timestampMs,
          commandId: queuedCmd.commandId,
        );
        await relayService.executeCommand(validated);
        await _dao.updateLocalGangRelayCmd(
          deviceId: validated.deviceId,
          gangId: validated.gangId,
          relayCmd: validated.desiredState,
          updatedAt: DateTime.now().millisecondsSinceEpoch,
        );
    }
  }

  bool _isPermanentError(Object error) {
    if (error is RelayRoutingException) {
      return error.isPermanentValidationError;
    }
    if (error is ArgumentError || error is FormatException) return true;
    if (error is FirebaseException) {
      final code = error.code.toLowerCase();
      if (code == 'permission-denied' ||
          code == 'unauthenticated' ||
          code == 'invalid-argument') {
        return true;
      }
    }
    final msg = error.toString().toLowerCase();
    return msg.contains('permission-denied') ||
        msg.contains('permission_denied') ||
        msg.contains('unauthorized');
  }

  void _emitStatus(SyncStatusSnapshot snapshot) {
    _currentStatus = snapshot;
    if (!_statusController.isClosed) {
      _statusController.add(snapshot);
    }
  }

  void dispose() {
    _networkSub?.cancel();
    _networkSub = null;
    if (!_statusController.isClosed) {
      _statusController.close();
    }
  }
}
