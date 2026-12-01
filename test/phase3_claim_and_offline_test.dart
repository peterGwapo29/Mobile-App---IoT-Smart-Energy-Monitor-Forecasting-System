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
import 'package:myapp/models/pending_registration_model.dart';
import 'package:myapp/models/physical_device_model.dart';
import 'package:myapp/providers/device_provider.dart';
import 'package:myapp/services/auth_service.dart';
import 'package:myapp/services/claim_token_hasher.dart';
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
    tempDir = await Directory.systemTemp.createTemp('scalevision_p3_');
    dbPath = p.join(tempDir.path, 'phase3_test.db');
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

  PhysicalDevice buildUnclaimedSwitch(
    String id, {
    String claimStatus = 'unclaimed',
    String? owner,
  }) {
    return PhysicalDevice(
      deviceId: id,
      serialNumber: 'SN-$id',
      deviceType: ScaleDeviceType.switchDevice,
      hardwareModel: 'SV-SW-2G',
      hardwareVersion: '1.0',
      gangCount: 2,
      claimStatus: DeviceClaimStatus.fromString(claimStatus),
      ownerHouseId: owner,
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
    );
  }

  group('Phase 3 Atomic Claim, Security & Contention', () {
    test(
      'atomic multi-path claim writes both registry and household link, and blocks invalid token / wrong owner',
      () async {
        const token = '0123456789abcdef0123456789abcdef';
        final expectedHash = ClaimTokenHasher.hashToken(token);
        final serverRegistry = <String, Map<String, Object?>>{
          'SV-SW2-100': <String, Object?>{
            'claimStatus': 'unclaimed',
            'ownerHouseId': null,
            'secretHash': expectedHash,
          },
        };
        final serverHouseholds = <String, Map<String, Object?>>{};

        Future<PhysicalDevice> fetchServer(String deviceId) async {
          final row = serverRegistry[deviceId];
          if (row == null) {
            throw const DeviceRegistrationException(
              DeviceRegistrationErrorCode.notFound,
              'Not found',
            );
          }
          return buildUnclaimedSwitch(
            deviceId,
            claimStatus: row['claimStatus']!.toString(),
            owner: row['ownerHouseId']?.toString(),
          );
        }

        Future<void> atomicServerUpdate(Map<String, Object?> updates) async {
          // Simulates Firebase RTDB atomic rule evaluation.
          const deviceId = 'SV-SW2-100';
          final row = serverRegistry[deviceId]!;
          final proof = updates['device_registry/$deviceId/claimProofHash'];
          if (row['claimStatus'] != 'unclaimed' ||
              row['ownerHouseId'] != null ||
              proof != row['secretHash']) {
            throw Exception('PERMISSION_DENIED: permission-denied');
          }
          row['claimStatus'] = updates['device_registry/$deviceId/claimStatus'];
          row['ownerHouseId'] =
              updates['device_registry/$deviceId/ownerHouseId'];
          for (final entry in updates.entries) {
            if (entry.key.startsWith('households/')) {
              serverHouseholds[entry.key] = (entry.value as Map)
                  .cast<String, Object?>();
            }
          }
        }

        final registry = DeviceRegistryService(
          firebaseEnabled: true,
          fetchPhysicalDeviceOverride: fetchServer,
          atomicMultiPathUpdateOverride: atomicServerUpdate,
        );

        final device = await registry.fetchPhysicalDevice('SV-SW2-100');

        // 1) Invalid claim token must be rejected with zero household link written.
        await expectLater(
          registry.claimAndRegisterDevice(
            houseId: 'house_A',
            device: device,
            assignment: const HouseholdDevice(
              deviceId: 'SV-SW2-100',
              customName: 'Bedroom Switch',
              registeredAt: 1,
            ),
            claimTokenHash: ClaimTokenHasher.hashToken(
              'wrong_token_0000000000',
            ),
          ),
          throwsA(
            isA<DeviceRegistrationException>().having(
              (e) => e.code,
              'code',
              DeviceRegistrationErrorCode.invalidClaimToken,
            ),
          ),
        );
        expect(serverHouseholds, isEmpty);
        expect(serverRegistry['SV-SW2-100']!['claimStatus'], 'unclaimed');

        // 2) Valid token atomically claims device & writes household link with custom room/gangs.
        await registry.claimAndRegisterDevice(
          houseId: 'house_A',
          device: device,
          assignment: const HouseholdDevice(
            deviceId: 'SV-SW2-100',
            customName: 'Bedroom Switch',
            roomId: 'room_bedroom',
            registeredAt: 1,
            gangs: <String, GangConfig>{
              'gang_1': GangConfig(gangId: 'gang_1', customName: 'Main Light'),
              'gang_2': GangConfig(gangId: 'gang_2', customName: 'Ceiling Fan'),
            },
          ),
          claimTokenHash: expectedHash,
        );

        expect(serverRegistry['SV-SW2-100']!['claimStatus'], 'claimed');
        expect(serverRegistry['SV-SW2-100']!['ownerHouseId'], 'house_A');
        final link = serverHouseholds['households/house_A/devices/SV-SW2-100']!;
        expect(link['customName'], 'Bedroom Switch');
        expect(link['roomId'], 'room_bedroom');
        expect(link['deviceType'], 'switch');
        expect(link['gangCount'], 2);

        // 3) Second household cannot overwrite ownership.
        final claimedDevice = await registry.fetchPhysicalDevice('SV-SW2-100');
        expect(
          () => registry.validateClaimEligibility(
            device: claimedDevice,
            houseId: 'house_B',
          ),
          throwsA(
            isA<DeviceRegistrationException>().having(
              (e) => e.code,
              'code',
              DeviceRegistrationErrorCode.alreadyClaimedByOther,
            ),
          ),
        );

        registry.dispose();
      },
    );

    test(
      'simultaneous claims allow only one winner and create zero partial household links',
      () async {
        const token = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
        final expectedHash = ClaimTokenHasher.hashToken(token);
        final serverRegistry = <String, Map<String, Object?>>{
          'SV-RACE-1': <String, Object?>{
            'claimStatus': 'unclaimed',
            'ownerHouseId': null,
            'secretHash': expectedHash,
          },
        };
        final householdLinks = <String, Object?>{};
        Future<void> lockChain = Future<void>.value();

        Future<void> serializedServerUpdate(Map<String, Object?> updates) {
          final prev = lockChain;
          final next = Completer<void>();
          lockChain = next.future;
          return prev.then((_) async {
            try {
              await Future<void>.delayed(const Duration(milliseconds: 15));
              final row = serverRegistry['SV-RACE-1']!;
              if (row['claimStatus'] != 'unclaimed' ||
                  row['ownerHouseId'] != null) {
                throw Exception('permission-denied');
              }
              row['claimStatus'] =
                  updates['device_registry/SV-RACE-1/claimStatus'];
              row['ownerHouseId'] =
                  updates['device_registry/SV-RACE-1/ownerHouseId'];
              for (final e in updates.entries) {
                if (e.key.startsWith('households/')) {
                  householdLinks[e.key] = e.value;
                }
              }
            } finally {
              next.complete();
            }
          });
        }

        final svc = DeviceRegistryService(
          firebaseEnabled: true,
          fetchPhysicalDeviceOverride: (id) async => buildUnclaimedSwitch(
            id,
            claimStatus: serverRegistry[id]!['claimStatus']!.toString(),
            owner: serverRegistry[id]!['ownerHouseId']?.toString(),
          ),
          atomicMultiPathUpdateOverride: serializedServerUpdate,
        );

        final snapshot = buildUnclaimedSwitch('SV-RACE-1');

        var successes = 0;
        var conflicts = 0;
        await Future.wait(<Future<void>>[
          svc
              .claimAndRegisterDevice(
                houseId: 'house_1',
                device: snapshot,
                assignment: const HouseholdDevice(
                  deviceId: 'SV-RACE-1',
                  customName: 'H1 Switch',
                  registeredAt: 1,
                ),
                claimTokenHash: expectedHash,
              )
              .then((_) {
                successes++;
              })
              .catchError((Object e) {
                if (e is DeviceRegistrationException &&
                    e.code == DeviceRegistrationErrorCode.transactionConflict) {
                  conflicts++;
                }
              }),
          svc
              .claimAndRegisterDevice(
                houseId: 'house_2',
                device: snapshot,
                assignment: const HouseholdDevice(
                  deviceId: 'SV-RACE-1',
                  customName: 'H2 Switch',
                  registeredAt: 1,
                ),
                claimTokenHash: expectedHash,
              )
              .then((_) {
                successes++;
              })
              .catchError((Object e) {
                if (e is DeviceRegistrationException &&
                    e.code == DeviceRegistrationErrorCode.transactionConflict) {
                  conflicts++;
                }
              }),
        ]);

        expect(successes, 1);
        expect(conflicts, 1);
        expect(householdLinks.length, 1);
        svc.dispose();
      },
    );
  });

  group('Phase 3 SQLite v2->v3 Migration & Offline Pending Registration', () {
    test(
      'migrates v2 SQLite database cleanly to v3 preserving existing rows',
      () async {
        final migPath = p.join(tempDir.path, 'mig_v2_v3.db');
        final rawV2 = await databaseFactoryFfi.openDatabase(
          migPath,
          options: OpenDatabaseOptions(
            version: 2,
            onConfigure: (db) => db.execute('PRAGMA foreign_keys = ON;'),
            onCreate: (db, version) async {
              await LocalDatabase.createSchemaV1(db);
              await db.execute(
                "ALTER TABLE rooms ADD COLUMN data_source TEXT NOT NULL DEFAULT 'local_cache';",
              );
              await db.execute(
                "ALTER TABLE household_devices ADD COLUMN data_source TEXT NOT NULL DEFAULT 'local_cache';",
              );
            },
          ),
        );
        await rawV2.insert('rooms', <String, Object?>{
          'room_id': 'room_old',
          'household_id': 'house_1',
          'name': 'Existing Room',
          'created_at': 10,
          'updated_at': 10,
          'data_source': 'firebase_synced',
        });
        await rawV2.close();

        final upgraded = LocalDatabase(
          databaseFactoryOverride: databaseFactoryFfi,
          databasePathOverride: migPath,
        );
        expect(await upgraded.initialize(), isTrue);
        final upgradedDao = LocalDeviceDao(upgraded);
        expect(
          (await upgradedDao.getRooms('house_1')).single.name,
          'Existing Room',
        );

        final tables = await upgraded.db!.rawQuery(
          "SELECT name FROM sqlite_master WHERE type='table' AND name='pending_registrations';",
        );
        expect(tables, isNotEmpty);
        await upgraded.close();
      },
    );

    test(
      'offline QR scan saves non-authoritative pending intent and revalidates when online',
      () async {
        const token = '0123456789abcdef0123456789abcdef';
        const qr =
            'scalevision://claim?v=1&id=SV-OFFLINE-1&t=$token&hint=switch';
        var remoteOwner = null as String?;

        final connCtrl = StreamController<List<ConnectivityResult>>.broadcast();
        var currentConn = <ConnectivityResult>[ConnectivityResult.none];
        final connectivity = ConnectivityService(
          checkConnectivityOverride: () async => currentConn,
          onConnectivityChangedOverride: connCtrl.stream,
        );

        final registry = DeviceRegistryService(
          firebaseEnabled: true,
          fetchPhysicalDeviceOverride: (id) async => buildUnclaimedSwitch(
            id,
            claimStatus: remoteOwner == null ? 'unclaimed' : 'claimed',
            owner: remoteOwner,
          ),
          atomicMultiPathUpdateOverride: (_) async {},
        );
        final roomSvc = RoomService(firebaseEnabled: true);
        final syncManager = SyncManager(
          dao: dao,
          connectivity: connectivity,
          registryService: registry,
          roomService: roomSvc,
          firebaseEnabled: true,
        );
        await syncManager.initialize();

        final repo = OfflineDeviceRepository(
          dao: dao,
          registryService: registry,
          roomService: roomSvc,
          connectivity: connectivity,
          syncManager: syncManager,
          firebaseEnabled: true,
        );
        final auth = AuthService(
          firebaseEnabled: false,
        ); // houseId == house_demo
        final relay = RelayControlService(firebaseEnabled: false);
        final provider = DeviceProvider(
          authService: auth,
          registryService: registry,
          relayService: relay,
          roomService: roomSvc,
          repository: repo,
        );

        // Offline scan must NOT claim device and must store hashed token only.
        await expectLater(
          provider.lookupDeviceForQr(qr),
          throwsA(
            isA<DeviceRegistrationException>()
                .having(
                  (e) => e.code,
                  'code',
                  DeviceRegistrationErrorCode.offlinePending,
                )
                .having(
                  (e) => e.message,
                  'message',
                  contains('Pending Verification'),
                ),
          ),
        );
        expect(await dao.getHouseholdDevices('house_demo'), isEmpty);

        final pending = await provider.loadPendingRegistrations();
        expect(pending.length, 1);
        expect(pending.single.deviceId, 'SV-OFFLINE-1');
        expect(
          pending.single.claimTokenHash,
          ClaimTokenHasher.hashToken(token),
        );
        expect(pending.single.claimTokenHash, isNot(token));
        expect(
          pending.single.status,
          PendingRegistrationStatus.pendingVerification,
        );

        // Restore connectivity: case A — another household claimed it while offline.
        currentConn = <ConnectivityResult>[ConnectivityResult.wifi];
        connCtrl.add(currentConn);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        remoteOwner = 'house_other';

        await expectLater(
          provider.revalidatePendingRegistration('SV-OFFLINE-1'),
          throwsA(
            isA<DeviceRegistrationException>().having(
              (e) => e.code,
              'code',
              DeviceRegistrationErrorCode.alreadyClaimedByOther,
            ),
          ),
        );

        // Case B — still unclaimed when online: revalidation succeeds, registration clears pending row.
        remoteOwner = null;
        final verified = await provider.revalidatePendingRegistration(
          'SV-OFFLINE-1',
        );
        expect(verified.deviceId, 'SV-OFFLINE-1');

        await provider.registerDevice(
          device: verified,
          customName: 'Hallway Switch',
          gangs: const <String, GangConfig>{
            'gang_1': GangConfig(gangId: 'gang_1', customName: 'Hall Light'),
            'gang_2': GangConfig(gangId: 'gang_2', customName: 'Stairs Light'),
          },
          claimTokenHash: pending.single.claimTokenHash,
        );
        expect(await provider.loadPendingRegistrations(), isEmpty);

        provider.dispose();
        syncManager.dispose();
        connectivity.dispose();
        await connCtrl.close();
        registry.dispose();
        roomSvc.dispose();
        relay.dispose();
      },
    );
  });
}
