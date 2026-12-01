import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myapp/data/local_database.dart';
import 'package:myapp/data/local_device_dao.dart';
import 'package:myapp/data/offline_device_repository.dart';
import 'package:myapp/models/device_capabilities_model.dart';
import 'package:myapp/models/gang_model.dart';
import 'package:myapp/models/household_device_model.dart';
import 'package:myapp/models/physical_device_model.dart';
import 'package:myapp/models/relay_command_model.dart';
import 'package:myapp/models/sync_queue_item.dart';
import 'package:myapp/providers/device_provider.dart';
import 'package:myapp/services/auth_service.dart';
import 'package:myapp/services/connectivity_service.dart';
import 'package:myapp/services/device_registry_service.dart';
import 'package:myapp/services/relay_control_service.dart';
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

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('scalevision_p5_');
    dbPath = p.join(tempDir.path, 'phase5_test.db');
    localDb = LocalDatabase(
      databaseFactoryOverride: databaseFactoryFfi,
      databasePathOverride: dbPath,
    );
    await localDb.initialize();
    dao = LocalDeviceDao(localDb);
  });

  tearDown(() async {
    await localDb.close();
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  PhysicalDevice buildPhysical(
    String id, {
    int gangCount = 3,
    String ownerHouseId = 'house_demo',
    DeviceClaimStatus claimStatus = DeviceClaimStatus.claimed,
    bool gang2HasRelay = true,
  }) {
    final specs = <String, GangSpec>{
      for (var i = 1; i <= gangCount; i++)
        'gang_$i': GangSpec(
          gangId: 'gang_$i',
          gangNumber: i,
          hasRelay: i == 2 ? gang2HasRelay : true,
          hasMonitoring: false,
        ),
    };
    return PhysicalDevice(
      deviceId: id,
      serialNumber: 'SN-$id',
      deviceType: ScaleDeviceType.switchDevice,
      hardwareModel: 'SV-SW-${gangCount}G',
      hardwareVersion: '1.0',
      gangCount: gangCount,
      claimStatus: claimStatus,
      ownerHouseId: ownerHouseId,
      capabilities: const DeviceCapabilities(relayControl: true),
      gangSpecs: specs,
    );
  }

  HouseholdDevice buildAssignment(
    String id, {
    int gangCount = 3,
    Map<String, String>? legacyPaths,
  }) {
    return HouseholdDevice(
      deviceId: id,
      customName: 'Device $id',
      registeredAt: 1764580000000,
      gangs: <String, GangConfig>{
        for (var i = 1; i <= gangCount; i++)
          'gang_$i': GangConfig(
            gangId: 'gang_$i',
            customName: 'Gang $i',
            legacyRelayPath: legacyPaths?['gang_$i'],
          ),
      },
    );
  }

  group('Phase 5 Validated Relay Routing & Hardware Compatibility', () {
    test(
      'routes canonical 1G/2G/3G commands and explicit legacy Switch 1/2 paths, and rejects unauthorized/invalid targets',
      () async {
        final recordedWrites = <String, bool>{};
        final relay = RelayControlService(
          firebaseEnabled: true,
          setRelayOverride: (path, state) async {
            recordedWrites[path] = state;
          },
          watchRelayOverride: (_) => const Stream<bool>.empty(),
        );

        final conn = ConnectivityService(
          checkConnectivityOverride: () async => <ConnectivityResult>[
            ConnectivityResult.wifi,
          ],
          onConnectivityChangedOverride:
              const Stream<List<ConnectivityResult>>.empty(),
        );
        await conn.start();

        final physicals = <String, PhysicalDevice>{
          'SV-SW3-001': buildPhysical('SV-SW3-001', gangCount: 3),
          'SV-LEG-001': buildPhysical('SV-LEG-001', gangCount: 2),
          'SV-MON-001': buildPhysical(
            'SV-MON-001',
            gangCount: 2,
            gang2HasRelay: false,
          ),
          'SV-OTHER-001': buildPhysical(
            'SV-OTHER-001',
            gangCount: 1,
            ownerHouseId: 'house_other',
          ),
          'SV-DIS-001': buildPhysical(
            'SV-DIS-001',
            gangCount: 1,
            claimStatus: DeviceClaimStatus.disabled,
          ),
          'SV-BAD-001': PhysicalDevice(
            deviceId: 'SV-BAD-001',
            serialNumber: 'SN-BAD',
            deviceType: ScaleDeviceType.switchDevice,
            hardwareModel: 'SV-BAD',
            hardwareVersion: '1.0',
            gangCount: 3, // mismatch: only 2 specs
            claimStatus: DeviceClaimStatus.claimed,
            ownerHouseId: 'house_demo',
            capabilities: const DeviceCapabilities(relayControl: true),
            gangSpecs: const <String, GangSpec>{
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
          ),
        };

        final remoteAssignments = <String, HouseholdDevice>{
          'SV-SW3-001': buildAssignment('SV-SW3-001', gangCount: 3),
          'SV-LEG-001': buildAssignment(
            'SV-LEG-001',
            gangCount: 2,
            legacyPaths: const <String, String>{
              'gang_1': '/switches/switch_gang_1/relayCmd',
              'gang_2': 'switches/switch_gang_2/relayCmd',
            },
          ),
          'SV-MON-001': buildAssignment('SV-MON-001', gangCount: 2),
          'SV-OTHER-001': buildAssignment('SV-OTHER-001', gangCount: 1),
          'SV-DIS-001': buildAssignment('SV-DIS-001', gangCount: 1),
          'SV-BAD-001': buildAssignment('SV-BAD-001', gangCount: 2),
        };

        final registry = DeviceRegistryService(
          firebaseEnabled: true,
          fetchPhysicalDeviceOverride: (id) async => physicals[id]!,
        );
        final roomSvc = RoomService(firebaseEnabled: true);
        final syncManager = SyncManager(
          dao: dao,
          connectivity: conn,
          registryService: registry,
          roomService: roomSvc,
          relayService: relay,
          firebaseEnabled: true,
        );
        await syncManager.initialize();

        // Pre-cache physical metadata in SQLite so sync stream / cache hydration works.
        for (final dev in physicals.values) {
          await dao.upsertPhysicalDevice(dev);
        }

        final repo = OfflineDeviceRepository(
          dao: dao,
          registryService: registry,
          roomService: roomSvc,
          connectivity: conn,
          syncManager: syncManager,
          relayService: relay,
          firebaseEnabled: true,
          watchRoomsRemoteOverride: (_) => Stream.value(const []),
          watchHouseholdDevicesRemoteOverride: (_) =>
              Stream.value(remoteAssignments),
          watchPhysicalDeviceRemoteOverride: (id) =>
              Stream.value(physicals[id]),
          watchDeviceRuntimeRemoteOverride: (id) =>
              Stream.value(DeviceRuntime(deviceId: id)),
        );

        final auth = AuthService(firebaseEnabled: false); // house_demo
        final provider = DeviceProvider(
          authService: auth,
          registryService: registry,
          relayService: relay,
          roomService: roomSvc,
          repository: repo,
        );
        provider.attach();
        for (
          var i = 0;
          i < 60 &&
              (provider.devices.length < 6 ||
                  provider.devices.any((d) => d.physical == null));
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 25));
        }
        expect(provider.devices.length, 6);
        expect(provider.devices.every((d) => d.physical != null), isTrue);

        // 1) Canonical 3-gang routing (ON & OFF)
        await provider.sendGangRelayCommand(
          deviceId: 'SV-SW3-001',
          gangId: 'gang_3',
          state: true,
        );
        expect(
          recordedWrites['device_runtime/SV-SW3-001/gangs/gang_3/relayCmd'],
          isTrue,
        );
        await provider.sendGangRelayCommand(
          deviceId: 'SV-SW3-001',
          gangId: 'gang_3',
          state: false,
        );
        expect(
          recordedWrites['device_runtime/SV-SW3-001/gangs/gang_3/relayCmd'],
          isFalse,
        );

        // 2) Legacy adapter routes explicitly configured Switch 1/2
        await provider.sendGangRelayCommand(
          deviceId: 'SV-LEG-001',
          gangId: 'gang_1',
          state: true,
        );
        expect(recordedWrites['switches/switch_gang_1/relayCmd'], isTrue);

        // 3) Unknown device rejected
        await expectLater(
          provider.sendGangRelayCommand(
            deviceId: 'SV-UNKNOWN',
            gangId: 'gang_1',
            state: true,
          ),
          throwsA(
            isA<RelayRoutingException>().having(
              (e) => e.code,
              'code',
              RelayRoutingErrorCode.deviceNotRegistered,
            ),
          ),
        );

        // 4) Other household device rejected
        await expectLater(
          provider.sendGangRelayCommand(
            deviceId: 'SV-OTHER-001',
            gangId: 'gang_1',
            state: true,
          ),
          throwsA(
            isA<RelayRoutingException>().having(
              (e) => e.code,
              'code',
              RelayRoutingErrorCode.unauthorizedHousehold,
            ),
          ),
        );

        // 5) Disabled device rejected
        await expectLater(
          provider.sendGangRelayCommand(
            deviceId: 'SV-DIS-001',
            gangId: 'gang_1',
            state: true,
          ),
          throwsA(
            isA<RelayRoutingException>().having(
              (e) => e.code,
              'code',
              RelayRoutingErrorCode.deviceUnavailable,
            ),
          ),
        );

        // 6) Nonexistent physical gang rejected
        await expectLater(
          provider.sendGangRelayCommand(
            deviceId: 'SV-SW3-001',
            gangId: 'gang_99',
            state: true,
          ),
          throwsA(
            isA<RelayRoutingException>().having(
              (e) => e.code,
              'code',
              RelayRoutingErrorCode.invalidGang,
            ),
          ),
        );

        // 7) Monitoring-only gang (hasRelay == false) rejected
        await expectLater(
          provider.sendGangRelayCommand(
            deviceId: 'SV-MON-001',
            gangId: 'gang_2',
            state: true,
          ),
          throwsA(
            isA<RelayRoutingException>().having(
              (e) => e.code,
              'code',
              RelayRoutingErrorCode.relayUnsupported,
            ),
          ),
        );

        // 8) Invalid metadata rejected
        await expectLater(
          provider.sendGangRelayCommand(
            deviceId: 'SV-BAD-001',
            gangId: 'gang_1',
            state: true,
          ),
          throwsA(
            isA<RelayRoutingException>().having(
              (e) => e.code,
              'code',
              RelayRoutingErrorCode.invalidMetadata,
            ),
          ),
        );

        // 9) Untrusted arbitrary legacy path rejected
        await expectLater(
          provider.sendGangRelayCommand(
            deviceId: 'SV-SW3-001',
            gangId: 'gang_1',
            state: true,
            legacyRelayPath: 'arbitrary/evil/path',
          ),
          throwsA(
            isA<RelayRoutingException>().having(
              (e) => e.code,
              'code',
              RelayRoutingErrorCode.invalidLegacyRoute,
            ),
          ),
        );

        await Future<void>.delayed(const Duration(milliseconds: 50));
        provider.dispose();
        syncManager.dispose();
        conn.dispose();
        registry.dispose();
        relay.dispose();
        roomSvc.dispose();
      },
    );

    test(
      'guards rapid duplicate commands, allows concurrent multi-gang toggles, and handles failure + retry recovery',
      () async {
        final gate = Completer<void>();
        var shouldFailFirst = false;
        final writes = <String>[];

        final relay = RelayControlService(
          firebaseEnabled: true,
          setRelayOverride: (path, state) async {
            if (path.endsWith('gang_1/relayCmd') && !gate.isCompleted) {
              await gate.future;
            }
            if (shouldFailFirst) {
              shouldFailFirst = false;
              throw Exception('transient RTDB write error');
            }
            writes.add('$path=$state');
          },
          watchRelayOverride: (_) => const Stream<bool>.empty(),
        );

        final registry = DeviceRegistryService(firebaseEnabled: false);
        final roomSvc = RoomService(firebaseEnabled: false);
        final auth = AuthService(firebaseEnabled: false);

        // Register a canonical 2-gang switch cleanly into house_demo.
        const canonSwitch = PhysicalDevice(
          deviceId: 'SV-SW2-CANON02',
          serialNumber: 'SN-CANON-SW2',
          deviceType: ScaleDeviceType.switchDevice,
          hardwareModel: 'ScaleVision 2G Switch',
          hardwareVersion: '1.0',
          gangCount: 2,
          claimStatus: DeviceClaimStatus.unclaimed,
          capabilities: DeviceCapabilities(
            relayControl: true,
            electricityMonitoring: true,
          ),
          gangSpecs: <String, GangSpec>{
            'gang_1': GangSpec(
              gangId: 'gang_1',
              gangNumber: 1,
              hasRelay: true,
              hasMonitoring: true,
              sensorType: GangSensorType.pzem004t,
              monitoringSerialNumber: 'PZEM-CANON-01',
            ),
            'gang_2': GangSpec(
              gangId: 'gang_2',
              gangNumber: 2,
              hasRelay: true,
              hasMonitoring: true,
              sensorType: GangSensorType.pzem004t,
              monitoringSerialNumber: 'PZEM-CANON-02',
            ),
          },
        );
        registry.registerDemoProvisionedDevice(
          device: canonSwitch,
          claimTokenHash: 'canon_hash',
          normalizedSerial: 'SN-CANON-SW2',
        );
        await registry.claimAndRegisterDevice(
          houseId: 'house_demo',
          device: canonSwitch,
          claimTokenHash: 'canon_hash',
          assignment: const HouseholdDevice(
            deviceId: 'SV-SW2-CANON02',
            customName: 'Canonical Switch',
            registeredAt: 1000,
            gangs: <String, GangConfig>{
              'gang_1': GangConfig(gangId: 'gang_1', customName: 'Switch 1'),
              'gang_2': GangConfig(gangId: 'gang_2', customName: 'Switch 2'),
            },
          ),
        );

        final provider = DeviceProvider(
          authService: auth,
          registryService: registry,
          relayService: relay,
          roomService: roomSvc,
        );
        provider.attach();
        await Future<void>.delayed(const Duration(milliseconds: 30));

        // Rapid in-flight toggle on gang_1 blocks duplicate while gang_2 works concurrently.
        final inFlight = provider.sendGangRelayCommand(
          deviceId: 'SV-SW2-CANON02',
          gangId: 'gang_1',
          state: false,
        );
        expect(
          provider.gangControlSnapshot('SV-SW2-CANON02', 'gang_1').isInFlight,
          isTrue,
        );

        await expectLater(
          provider.sendGangRelayCommand(
            deviceId: 'SV-SW2-CANON02',
            gangId: 'gang_1',
            state: true,
          ),
          throwsA(
            isA<RelayRoutingException>().having(
              (e) => e.code,
              'code',
              RelayRoutingErrorCode.commandInFlight,
            ),
          ),
        );

        // Gang 2 toggles cleanly while Gang 1 is still in-flight!
        await provider.sendGangRelayCommand(
          deviceId: 'SV-SW2-CANON02',
          gangId: 'gang_2',
          state: true,
        );
        expect(
          writes,
          contains('device_runtime/SV-SW2-CANON02/gangs/gang_2/relayCmd=true'),
        );

        gate.complete();
        await inFlight;
        expect(
          writes,
          contains('device_runtime/SV-SW2-CANON02/gangs/gang_1/relayCmd=false'),
        );

        // Command failure reconciles error state, then retry recovers cleanly.
        shouldFailFirst = true;
        await expectLater(
          provider.sendGangRelayCommand(
            deviceId: 'SV-SW2-CANON02',
            gangId: 'gang_2',
            state: false,
          ),
          throwsA(isA<RelayRoutingException>()),
        );
        final errSnap = provider.gangControlSnapshot(
          'SV-SW2-CANON02',
          'gang_2',
        );
        expect(errSnap.displayState, RelayDisplayState.error);
        expect(errSnap.lastError, isNotNull);

        final retried = await provider.retryGangCommand(
          'SV-SW2-CANON02',
          'gang_2',
        );
        expect(retried?.displayState, isNot(RelayDisplayState.error));
        expect(
          writes.last,
          'device_runtime/SV-SW2-CANON02/gangs/gang_2/relayCmd=false',
        );

        await Future<void>.delayed(const Duration(milliseconds: 50));
        provider.dispose();
        registry.dispose();
        relay.dispose();
        roomSvc.dispose();
      },
    );

    test(
      'distinguishes UNKNOWN, PENDING hardware confirmation, and CONFIRMED states accurately',
      () async {
        final runtimeCtrl = StreamController<DeviceRuntime>.broadcast();
        final registry = DeviceRegistryService(firebaseEnabled: false);
        final relay = RelayControlService(firebaseEnabled: false);
        final roomSvc = RoomService(firebaseEnabled: false);
        final auth = AuthService(firebaseEnabled: false);

        final conn = ConnectivityService(
          checkConnectivityOverride: () async => <ConnectivityResult>[
            ConnectivityResult.wifi,
          ],
          onConnectivityChangedOverride:
              const Stream<List<ConnectivityResult>>.empty(),
        );
        await conn.start();

        final physical = buildPhysical('SV-STATE-1', gangCount: 1);
        final assignment = buildAssignment('SV-STATE-1', gangCount: 1);
        await dao.upsertPhysicalDevice(physical);

        final syncManager = SyncManager(
          dao: dao,
          connectivity: conn,
          registryService: registry,
          roomService: roomSvc,
          relayService: relay,
          firebaseEnabled: true,
        );
        await syncManager.initialize();

        final repo = OfflineDeviceRepository(
          dao: dao,
          registryService: registry,
          roomService: roomSvc,
          connectivity: conn,
          syncManager: syncManager,
          relayService: relay,
          firebaseEnabled: true,
          watchRoomsRemoteOverride: (_) => Stream.value(const []),
          watchHouseholdDevicesRemoteOverride: (_) =>
              Stream.value(<String, HouseholdDevice>{'SV-STATE-1': assignment}),
          watchPhysicalDeviceRemoteOverride: (_) => Stream.value(physical),
          watchDeviceRuntimeRemoteOverride: (_) => runtimeCtrl.stream,
        );

        final provider = DeviceProvider(
          authService: auth,
          registryService: registry,
          relayService: relay,
          roomService: roomSvc,
          repository: repo,
        );
        provider.attach();
        for (var i = 0; i < 40 && provider.devices.isEmpty; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }

        // No runtime / no command -> UNKNOWN
        final unknownSnap = provider.gangControlSnapshot(
          'SV-STATE-1',
          'gang_1',
        );
        expect(unknownSnap.displayState, RelayDisplayState.unknown);
        expect(unknownSnap.hasHardwareFeedback, isFalse);

        // Runtime arrives with relayState == true -> Confirmed ON
        runtimeCtrl.add(
          const DeviceRuntime(
            deviceId: 'SV-STATE-1',
            online: true,
            gangs: <String, GangRuntime>{
              'gang_1': GangRuntime(
                gangId: 'gang_1',
                relayCmd: true,
                relayState: true,
              ),
            },
          ),
        );
        for (
          var i = 0;
          i < 40 &&
              provider
                      .gangControlSnapshot('SV-STATE-1', 'gang_1')
                      .displayState !=
                  RelayDisplayState.on;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        final onSnap = provider.gangControlSnapshot('SV-STATE-1', 'gang_1');
        expect(onSnap.displayState, RelayDisplayState.on);
        expect(onSnap.confirmedState, isTrue);

        // Runtime reports relayCmd != relayState -> PENDING
        runtimeCtrl.add(
          const DeviceRuntime(
            deviceId: 'SV-STATE-1',
            online: true,
            gangs: <String, GangRuntime>{
              'gang_1': GangRuntime(
                gangId: 'gang_1',
                relayCmd: false,
                relayState: true,
              ),
            },
          ),
        );
        for (
          var i = 0;
          i < 40 &&
              provider
                      .gangControlSnapshot('SV-STATE-1', 'gang_1')
                      .displayState !=
                  RelayDisplayState.pending;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        final pendingSnap = provider.gangControlSnapshot(
          'SV-STATE-1',
          'gang_1',
        );
        expect(pendingSnap.displayState, RelayDisplayState.pending);

        await runtimeCtrl.close();
        await Future<void>.delayed(const Duration(milliseconds: 50));
        provider.dispose();
        syncManager.dispose();
        conn.dispose();
        registry.dispose();
        relay.dispose();
        roomSvc.dispose();
      },
    );
  });

  group('Phase 5 Offline Relay Queue & Reconnect Synchronization', () {
    test(
      'queues offline relay commands in existing sync_queue, coalesces duplicates, persists across restart, and syncs on reconnect',
      () async {
        final connCtrl = StreamController<List<ConnectivityResult>>.broadcast();
        var currentConn = <ConnectivityResult>[ConnectivityResult.none];
        final conn = ConnectivityService(
          checkConnectivityOverride: () async => currentConn,
          onConnectivityChangedOverride: connCtrl.stream,
        );
        await conn.start();

        final sentCommands = <String>[];
        final relay = RelayControlService(
          firebaseEnabled: true,
          setRelayOverride: (path, state) async {
            sentCommands.add('$path=$state');
          },
        );
        final registry = DeviceRegistryService(firebaseEnabled: true);
        final roomSvc = RoomService(firebaseEnabled: true);

        final physical = buildPhysical('SV-OFF-P5', gangCount: 2);
        final assignment = buildAssignment('SV-OFF-P5', gangCount: 2);
        await dao.upsertPhysicalDevice(physical);
        await dao.upsertHouseholdDevice(
          'house_demo',
          assignment,
          updatedAt: 1000,
          syncedAt: 1000,
        );

        final syncManager = SyncManager(
          dao: dao,
          connectivity: conn,
          registryService: registry,
          roomService: roomSvc,
          relayService: relay,
          firebaseEnabled: true,
        );
        await syncManager.initialize();

        final repo = OfflineDeviceRepository(
          dao: dao,
          registryService: registry,
          roomService: roomSvc,
          connectivity: conn,
          syncManager: syncManager,
          relayService: relay,
          firebaseEnabled: true,
          watchRoomsRemoteOverride: (_) => const Stream.empty(),
          watchHouseholdDevicesRemoteOverride: (_) => const Stream.empty(),
          watchPhysicalDeviceRemoteOverride: (_) => const Stream.empty(),
          watchDeviceRuntimeRemoteOverride: (_) => const Stream.empty(),
        );
        final auth = AuthService(firebaseEnabled: false);
        final provider = DeviceProvider(
          authService: auth,
          registryService: registry,
          relayService: relay,
          roomService: roomSvc,
          repository: repo,
        );
        provider.attach();
        for (
          var i = 0;
          i < 40 && provider.deviceById('SV-OFF-P5')?.physical == null;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }

        // 1) Toggle gang_1 ON then OFF while offline -> coalesces into 1 queue row.
        final q1 = await provider.sendGangRelayCommand(
          deviceId: 'SV-OFF-P5',
          gangId: 'gang_1',
          state: true,
        );
        expect(q1.isQueuedOffline, isTrue);
        expect(q1.displayState, RelayDisplayState.pending);
        expect(sentCommands, isEmpty);

        final q2 = await provider.sendGangRelayCommand(
          deviceId: 'SV-OFF-P5',
          gangId: 'gang_1',
          state: false,
        );
        expect(q2.isQueuedOffline, isTrue);
        expect(q2.requestedState, isFalse);

        final queuedRows = await dao.getPendingRelayCommands('house_demo');
        expect(queuedRows.length, 1);
        expect(queuedRows.single.operationType, SyncOperationType.relayCommand);
        expect(queuedRows.single.payload['desiredState'], isFalse);

        // 2) Simulate app restart while still offline -> provider rehydrates pending status.
        await Future<void>.delayed(const Duration(milliseconds: 50));
        provider.dispose();
        final restartedProvider = DeviceProvider(
          authService: auth,
          registryService: registry,
          relayService: relay,
          roomService: roomSvc,
          repository: repo,
        );
        restartedProvider.attach();
        for (
          var i = 0;
          i < 40 &&
              !restartedProvider
                  .gangControlSnapshot('SV-OFF-P5', 'gang_1')
                  .isQueuedOffline;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }

        final hydratedSnap = restartedProvider.gangControlSnapshot(
          'SV-OFF-P5',
          'gang_1',
        );
        expect(hydratedSnap.isQueuedOffline, isTrue);
        expect(hydratedSnap.requestedState, isFalse);

        // 3) Reconnect -> SyncManager dispatches only the latest coalesced command.
        currentConn = <ConnectivityResult>[ConnectivityResult.wifi];
        connCtrl.add(currentConn);
        for (
          var i = 0;
          i < 40 &&
              ((await dao.getPendingRelayCommands('house_demo')).isNotEmpty ||
                  restartedProvider
                      .gangControlSnapshot('SV-OFF-P5', 'gang_1')
                      .isQueuedOffline);
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }

        expect(sentCommands, <String>[
          'device_runtime/SV-OFF-P5/gangs/gang_1/relayCmd=false',
        ]);
        expect(await dao.getPendingRelayCommands('house_demo'), isEmpty);
        final afterSyncSnap = restartedProvider.gangControlSnapshot(
          'SV-OFF-P5',
          'gang_1',
        );
        expect(afterSyncSnap.isQueuedOffline, isFalse);

        restartedProvider.dispose();
        syncManager.dispose();
        conn.dispose();
        await connCtrl.close();
        registry.dispose();
        relay.dispose();
        roomSvc.dispose();
      },
    );

    test(
      'marks queued offline command as permanent error without dispatching if device is unregistered before reconnect',
      () async {
        final connCtrl = StreamController<List<ConnectivityResult>>.broadcast();
        var currentConn = <ConnectivityResult>[ConnectivityResult.none];
        final conn = ConnectivityService(
          checkConnectivityOverride: () async => currentConn,
          onConnectivityChangedOverride: connCtrl.stream,
        );
        await conn.start();

        var sentCount = 0;
        final relay = RelayControlService(
          firebaseEnabled: true,
          setRelayOverride: (_, _) async {
            sentCount++;
          },
        );
        final registry = DeviceRegistryService(firebaseEnabled: true);
        final roomSvc = RoomService(firebaseEnabled: true);

        final physical = buildPhysical('SV-DEL-P5', gangCount: 1);
        final assignment = buildAssignment('SV-DEL-P5', gangCount: 1);
        await dao.upsertPhysicalDevice(physical);
        await dao.upsertHouseholdDevice('house_demo', assignment, updatedAt: 1);

        final syncManager = SyncManager(
          dao: dao,
          connectivity: conn,
          registryService: registry,
          roomService: roomSvc,
          relayService: relay,
          firebaseEnabled: true,
        );
        await syncManager.initialize();

        final repo = OfflineDeviceRepository(
          dao: dao,
          registryService: registry,
          roomService: roomSvc,
          connectivity: conn,
          syncManager: syncManager,
          relayService: relay,
          firebaseEnabled: true,
          watchRoomsRemoteOverride: (_) => const Stream.empty(),
          watchHouseholdDevicesRemoteOverride: (_) => const Stream.empty(),
          watchPhysicalDeviceRemoteOverride: (_) => const Stream.empty(),
          watchDeviceRuntimeRemoteOverride: (_) => const Stream.empty(),
        );
        final auth = AuthService(firebaseEnabled: false);
        final provider = DeviceProvider(
          authService: auth,
          registryService: registry,
          relayService: relay,
          roomService: roomSvc,
          repository: repo,
        );
        provider.attach();
        for (
          var i = 0;
          i < 40 && provider.deviceById('SV-DEL-P5')?.physical == null;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }

        await provider.sendGangRelayCommand(
          deviceId: 'SV-DEL-P5',
          gangId: 'gang_1',
          state: true,
        );

        // Device gets deleted locally before connectivity returns.
        await dao.deleteHouseholdDevice('house_demo', 'SV-DEL-P5');

        currentConn = <ConnectivityResult>[ConnectivityResult.wifi];
        connCtrl.add(currentConn);
        await Future<void>.delayed(const Duration(milliseconds: 60));

        expect(sentCount, 0);
        final counts = await dao.getQueueCounts();
        expect(counts.failed, 1);

        await Future<void>.delayed(const Duration(milliseconds: 50));
        provider.dispose();
        syncManager.dispose();
        conn.dispose();
        await connCtrl.close();
        registry.dispose();
        relay.dispose();
        roomSvc.dispose();
      },
    );
  });
}
