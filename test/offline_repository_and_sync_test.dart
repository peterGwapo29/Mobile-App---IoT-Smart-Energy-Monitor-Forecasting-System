import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myapp/data/local_database.dart';
import 'package:myapp/data/local_device_dao.dart';
import 'package:myapp/data/offline_device_repository.dart';
import 'package:myapp/models/gang_model.dart';
import 'package:myapp/models/household_device_model.dart';
import 'package:myapp/models/room_model.dart';
import 'package:myapp/models/sync_queue_item.dart';
import 'package:myapp/services/connectivity_service.dart';
import 'package:myapp/services/device_registry_service.dart';
import 'package:myapp/services/room_service.dart';
import 'package:myapp/services/sync_manager.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
  });

  late Directory tempDir;
  late String dbPath;
  late LocalDatabase localDb;
  late LocalDeviceDao dao;
  late StreamController<List<ConnectivityResult>> connectivityController;
  late List<ConnectivityResult> currentConnectivity;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('scalevision_sync_');
    dbPath = p.join(tempDir.path, 'sync_test.db');
    localDb = LocalDatabase(
      databaseFactoryOverride: databaseFactoryFfi,
      databasePathOverride: dbPath,
    );
    await localDb.initialize();
    dao = LocalDeviceDao(localDb);
    connectivityController =
        StreamController<List<ConnectivityResult>>.broadcast();
    currentConnectivity = <ConnectivityResult>[ConnectivityResult.wifi];
  });

  tearDown(() async {
    await connectivityController.close();
    await localDb.close();
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  ConnectivityService buildConnectivity() {
    return ConnectivityService(
      checkConnectivityOverride: () async => currentConnectivity,
      onConnectivityChangedOverride: connectivityController.stream,
    );
  }

  group('ConnectivityService & SyncManager', () {
    test(
      'processes pending operations on offline-to-online transition without duplicates',
      () async {
        currentConnectivity = <ConnectivityResult>[ConnectivityResult.none];
        final connectivity = buildConnectivity();
        final executed = <String>[];

        final manager = SyncManager(
          dao: dao,
          connectivity: connectivity,
          registryService: DeviceRegistryService(firebaseEnabled: false),
          roomService: RoomService(firebaseEnabled: false),
          firebaseEnabled: true,
          remoteExecutorOverride: (item) async {
            executed.add('${item.operationType.wireValue}:${item.entityId}');
          },
        );
        await manager.initialize();

        expect(manager.currentStatus.state, AppSyncState.offline);

        // Enqueue two updates for the same room: coalescing should keep 1 row.
        await dao.enqueueOrCoalesce(
          SyncQueueItem(
            operationType: SyncOperationType.roomUpsert,
            entityType: 'room',
            entityId: 'room_1',
            householdId: 'house_1',
            payload: const <String, dynamic>{
              'name': 'Old Name',
              'createdAt': 100,
            },
            createdAt: 100,
            updatedAt: 100,
            idempotencyKey: 'room_upsert:house_1:room_1',
          ),
        );
        await dao.enqueueOrCoalesce(
          SyncQueueItem(
            operationType: SyncOperationType.roomUpsert,
            entityType: 'room',
            entityId: 'room_1',
            householdId: 'house_1',
            payload: const <String, dynamic>{
              'name': 'Living Room',
              'createdAt': 100,
            },
            createdAt: 100,
            updatedAt: 200,
            idempotencyKey: 'room_upsert:house_1:room_1',
          ),
        );

        // Still offline: nothing executed.
        await manager.syncPendingOperations();
        expect(executed, isEmpty);
        expect((await dao.getEligibleOperations()).length, 1);

        // Transition to online -> triggers auto sync.
        final onlineSynced = manager.statusStream
            .firstWhere(
              (s) =>
                  s.state == AppSyncState.online &&
                  s.pendingCount == 0 &&
                  s.dataOrigin == DataOrigin.firebaseSynced,
            )
            .timeout(const Duration(seconds: 3));
        currentConnectivity = <ConnectivityResult>[ConnectivityResult.wifi];
        connectivityController.add(currentConnectivity);
        await onlineSynced;

        expect(executed, <String>['room_upsert:room_1']);
        expect(await dao.getEligibleOperations(), isEmpty);
        expect(manager.currentStatus.state, AppSyncState.online);
        expect(manager.currentStatus.dataOrigin, DataOrigin.firebaseSynced);

        // Subsequent manual sync does not re-execute completed rows.
        await manager.syncPendingOperations();
        expect(executed, <String>['room_upsert:room_1']);

        manager.dispose();
        connectivity.dispose();
      },
    );

    test(
      'prevents concurrent sync runs and handles transient vs permanent errors',
      () async {
        final connectivity = buildConnectivity();
        var failTransient = true;
        var activeRuns = 0;
        var maxConcurrentRuns = 0;

        final manager = SyncManager(
          dao: dao,
          connectivity: connectivity,
          registryService: DeviceRegistryService(firebaseEnabled: false),
          roomService: RoomService(firebaseEnabled: false),
          firebaseEnabled: true,
          remoteExecutorOverride: (item) async {
            activeRuns++;
            if (activeRuns > maxConcurrentRuns) {
              maxConcurrentRuns = activeRuns;
            }
            await Future<void>.delayed(const Duration(milliseconds: 25));
            activeRuns--;

            if (item.entityId == 'room_perm') {
              throw Exception('permission-denied by Firebase rules');
            }
            if (failTransient) {
              throw Exception('network timeout');
            }
          },
        );
        await manager.initialize();

        await dao.enqueueOrCoalesce(
          SyncQueueItem(
            operationType: SyncOperationType.roomUpsert,
            entityType: 'room',
            entityId: 'room_perm',
            householdId: 'house_1',
            payload: const <String, dynamic>{
              'name': 'Forbidden',
              'createdAt': 100,
            },
            createdAt: 100,
            updatedAt: 100,
            idempotencyKey: 'room_upsert:house_1:room_perm',
          ),
        );
        await dao.enqueueOrCoalesce(
          SyncQueueItem(
            operationType: SyncOperationType.roomUpsert,
            entityType: 'room',
            entityId: 'room_transient',
            householdId: 'house_1',
            payload: const <String, dynamic>{
              'name': 'Office',
              'createdAt': 101,
            },
            createdAt: 101,
            updatedAt: 101,
            idempotencyKey: 'room_upsert:house_1:room_transient',
          ),
        );

        // Trigger simultaneous sync calls.
        await Future.wait(<Future<void>>[
          manager.syncPendingOperations(),
          manager.syncPendingOperations(),
        ]);

        expect(maxConcurrentRuns, 1);
        // Permanent error stays permanentError and is excluded from eligible ops.
        final all = await dao.getAllQueueItems();
        final permItem = all.firstWhere((e) => e.entityId == 'room_perm');
        final transItem = all.firstWhere((e) => e.entityId == 'room_transient');
        expect(permItem.status, SyncOperationStatus.permanentError);
        expect(transItem.status, SyncOperationStatus.failed);
        expect(transItem.retryCount, greaterThanOrEqualTo(1));
        // Even though Wi-Fi is on, Firebase failure puts status into syncError.
        expect(connectivity.isNetworkOnline, isTrue);
        expect(connectivity.isFirebaseReachable, isFalse);
        expect(manager.currentStatus.state, AppSyncState.syncError);

        // Recover Firebase connectivity and retry transient op.
        failTransient = false;
        await manager.syncPendingOperations();
        final afterRetry = await dao.getAllQueueItems();
        expect(
          afterRetry.firstWhere((e) => e.entityId == 'room_transient').status,
          SyncOperationStatus.completed,
        );
        expect(
          afterRetry.firstWhere((e) => e.entityId == 'room_perm').retryCount,
          permItem.retryCount,
        );

        manager.dispose();
        connectivity.dispose();
      },
    );

    test('recovers interrupted in_progress operations on restart', () async {
      final id = await dao.enqueueOrCoalesce(
        SyncQueueItem(
          operationType: SyncOperationType.roomUpsert,
          entityType: 'room',
          entityId: 'room_crash',
          householdId: 'house_1',
          payload: const <String, dynamic>{'name': 'Patio', 'createdAt': 10},
          createdAt: 10,
          updatedAt: 10,
          idempotencyKey: 'room_upsert:house_1:room_crash',
        ),
      );
      await dao.markInProgress(id!);

      // Simulate restart by creating a fresh ConnectivityService + SyncManager.
      final connectivity = buildConnectivity();
      final synced = <String>[];
      final manager = SyncManager(
        dao: dao,
        connectivity: connectivity,
        registryService: DeviceRegistryService(firebaseEnabled: false),
        roomService: RoomService(firebaseEnabled: false),
        firebaseEnabled: true,
        remoteExecutorOverride: (item) async => synced.add(item.entityId),
      );
      await manager.initialize();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(synced, <String>['room_crash']);
      manager.dispose();
      connectivity.dispose();
    });

    test('demo mode never executes Firebase sync or reports synced', () async {
      final connectivity = buildConnectivity();
      var remoteCalled = false;
      final manager = SyncManager(
        dao: dao,
        connectivity: connectivity,
        registryService: DeviceRegistryService(firebaseEnabled: false),
        roomService: RoomService(firebaseEnabled: false),
        firebaseEnabled: false,
        remoteExecutorOverride: (_) async {
          remoteCalled = true;
        },
      );
      await manager.initialize();
      await manager.syncPendingOperations();

      expect(remoteCalled, isFalse);
      expect(manager.currentStatus.state, AppSyncState.demoMode);
      expect(manager.currentStatus.dataOrigin, DataOrigin.demo);

      manager.dispose();
      connectivity.dispose();
    });
  });

  group('OfflineDeviceRepository', () {
    test(
      'hydrates cached data immediately, updates cache from remote, and protects pending local edits',
      () async {
        final connectivity = buildConnectivity();
        final registry = DeviceRegistryService(firebaseEnabled: true);
        final roomsSvc = RoomService(firebaseEnabled: true);

        final manager = SyncManager(
          dao: dao,
          connectivity: connectivity,
          registryService: registry,
          roomService: roomsSvc,
          firebaseEnabled: true,
        );
        await manager.initialize();

        final remoteRoomsController =
            StreamController<List<RoomModel>>.broadcast();
        final remoteDevicesController =
            StreamController<Map<String, HouseholdDevice>>.broadcast();

        final repo = OfflineDeviceRepository(
          dao: dao,
          registryService: registry,
          roomService: roomsSvc,
          connectivity: connectivity,
          syncManager: manager,
          firebaseEnabled: true,
          watchRoomsRemoteOverride: (_) => remoteRoomsController.stream,
          watchHouseholdDevicesRemoteOverride: (_) =>
              remoteDevicesController.stream,
          upsertRoomRemoteOverride: (_, _) async {},
          deleteRoomRemoteOverride: (_, _) async {},
          updateDeviceRemoteOverride: (_, _) async {},
        );

        // Seed local cached room + device offline before listening.
        currentConnectivity = <ConnectivityResult>[ConnectivityResult.none];
        connectivityController.add(currentConnectivity);
        await Future<void>.delayed(const Duration(milliseconds: 20));

        final localRoom = await repo.createRoom(
          houseId: 'house_1',
          name: 'Offline Study',
        );

        await repo.updateHouseholdDevice(
          houseId: 'house_1',
          assignment: const HouseholdDevice(
            deviceId: 'SV-SW2-01',
            customName: 'Offline Switch Name',
            registeredAt: 1000,
            gangs: <String, GangConfig>{
              'gang_1': GangConfig(gangId: 'gang_1', customName: 'Desk Lamp'),
            },
          ),
        );

        // Stream emits cached room & cached device immediately.
        final emittedRooms = <List<RoomModel>>[];
        final firstRoomCached = Completer<void>();
        final remoteRoomSynced = Completer<void>();
        final roomSub = repo.watchRooms('house_1').listen((rooms) {
          emittedRooms.add(rooms);
          if (!firstRoomCached.isCompleted) {
            firstRoomCached.complete();
          }
          if (rooms.any((r) => r.roomId == 'room_remote_only') &&
              !remoteRoomSynced.isCompleted) {
            remoteRoomSynced.complete();
          }
        });
        final emittedDevices = <Map<String, HouseholdDevice>>[];
        final firstDevCached = Completer<void>();
        final remoteDeviceSynced = Completer<void>();
        final devSub = repo.watchHouseholdDevices('house_1').listen((devices) {
          emittedDevices.add(devices);
          if (!firstDevCached.isCompleted) {
            firstDevCached.complete();
          } else if (!remoteDeviceSynced.isCompleted) {
            remoteDeviceSynced.complete();
          }
        });

        await Future.wait(<Future<void>>[
          firstRoomCached.future.timeout(const Duration(seconds: 2)),
          firstDevCached.future.timeout(const Duration(seconds: 2)),
        ]);
        // Allow onListen to attach remote stream subscriptions right after initial emit.
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(emittedRooms.first.single.name, 'Offline Study');
        expect(
          emittedDevices.first['SV-SW2-01']?.customName,
          'Offline Switch Name',
        );

        // Remote pushes an older room + older device name while local edit is still pending.
        remoteRoomsController.add(<RoomModel>[
          RoomModel(
            roomId: localRoom.roomId,
            name: 'Stale Remote Name',
            createdAt: localRoom.createdAt,
          ),
          const RoomModel(
            roomId: 'room_remote_only',
            name: 'Dining Room',
            createdAt: 500,
          ),
        ]);
        remoteDevicesController.add(const <String, HouseholdDevice>{
          'SV-SW2-01': HouseholdDevice(
            deviceId: 'SV-SW2-01',
            customName: 'Stale Remote Switch',
            registeredAt: 1000,
          ),
        });

        await Future.wait(<Future<void>>[
          remoteRoomSynced.future.timeout(const Duration(seconds: 2)),
          remoteDeviceSynced.future.timeout(const Duration(seconds: 2)),
        ]);

        // Pending local room & device edits were protected, while Dining Room was cached!
        final latestRooms = emittedRooms.last;
        expect(
          latestRooms.firstWhere((r) => r.roomId == localRoom.roomId).name,
          'Offline Study',
        );
        expect(latestRooms.any((r) => r.roomId == 'room_remote_only'), isTrue);
        expect(
          emittedDevices.last['SV-SW2-01']?.customName,
          'Offline Switch Name',
        );

        await roomSub.cancel();
        await devSub.cancel();
        await remoteRoomsController.close();
        await remoteDevicesController.close();
        manager.dispose();
        connectivity.dispose();
        registry.dispose();
        roomsSvc.dispose();
      },
    );
  });
}
