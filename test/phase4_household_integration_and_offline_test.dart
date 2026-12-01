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
import 'package:myapp/models/qr_payload_model.dart';
import 'package:myapp/providers/device_provider.dart';
import 'package:myapp/services/admin_auth_service.dart';
import 'package:myapp/services/auth_service.dart';
import 'package:myapp/services/claim_token_hasher.dart';
import 'package:myapp/services/connectivity_service.dart';
import 'package:myapp/services/device_provisioning_service.dart';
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
    tempDir = await Directory.systemTemp.createTemp('scalevision_p4_');
    dbPath = p.join(tempDir.path, 'phase4_test.db');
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

  group('Phase 4 End-to-End Provision -> Claim & Lifecycle Enforcement', () {
    test(
      'provisioned device QR scans via Phase 3 lookup, atomically claims, preserves GangSpecs, and enforces disable/revoke',
      () async {
        // Simulated shared Firebase RTDB state.
        final registryTable = <String, PhysicalDevice>{};
        final secretsTable = <String, String>{};
        final serialsTable = <String, String>{};
        final householdTable = <String, HouseholdDevice>{};

        Future<PhysicalDevice> fetchServer(String deviceId) async {
          final found = registryTable[deviceId];
          if (found == null) {
            throw const DeviceRegistrationException(
              DeviceRegistrationErrorCode.notFound,
              'Device not found',
            );
          }
          return found;
        }

        final adminAuth = AdminAuthService(
          firebaseEnabled: true,
          checkAdminOverride: () async => true,
          adminUidOverride: () => 'admin_uid',
        );
        final conn = ConnectivityService(
          checkConnectivityOverride: () async => <ConnectivityResult>[
            ConnectivityResult.wifi,
          ],
          onConnectivityChangedOverride:
              const Stream<List<ConnectivityResult>>.empty(),
        );
        await conn.start();

        final serverRegistry = DeviceRegistryService(
          firebaseEnabled: true,
          fetchPhysicalDeviceOverride: fetchServer,
          atomicMultiPathUpdateOverride: (updates) async {
            // Simulate RTDB atomic claim rules against registryTable & secretsTable.
            final claimKeys = updates.keys
                .where(
                  (k) =>
                      k.startsWith('device_registry/') &&
                      k.endsWith('/claimStatus'),
                )
                .toList();
            if (claimKeys.isEmpty) return;
            final deviceId = claimKeys.first.split('/')[1];
            final current = registryTable[deviceId];
            final expectedSecret = secretsTable[deviceId];
            final proof = updates['device_registry/$deviceId/claimProofHash']
                ?.toString();

            if (current == null ||
                current.claimStatus != DeviceClaimStatus.unclaimed ||
                current.ownerHouseId != null ||
                proof == null ||
                proof != expectedSecret) {
              throw Exception('PERMISSION_DENIED: permission-denied');
            }

            final targetOwner =
                updates['device_registry/$deviceId/ownerHouseId']?.toString();
            registryTable[deviceId] = current.copyWith(
              claimStatus: DeviceClaimStatus.claimed,
              ownerHouseId: targetOwner,
              claimedAt: updates['device_registry/$deviceId/claimedAt'] as int?,
            );

            for (final entry in updates.entries) {
              if (entry.key.startsWith('households/')) {
                final map = (entry.value as Map).cast<dynamic, dynamic>();
                householdTable[entry.key] = HouseholdDevice.fromMap(
                  deviceId,
                  map,
                );
              }
            }
          },
        );

        final provisioning = DeviceProvisioningService(
          adminAuth: adminAuth,
          registryService: serverRegistry,
          connectivity: conn,
          firebaseEnabled: true,
          deviceExistsOverride: (id) async => registryTable.containsKey(id),
          serialExistsOverride: (s) async => serialsTable.containsKey(s),
          atomicProvisionUpdateOverride: (updates) async {
            for (final entry in updates.entries) {
              if (entry.key.startsWith('device_registry/')) {
                final id = entry.key.split('/')[1];
                final map = (entry.value as Map).cast<dynamic, dynamic>();
                registryTable[id] = PhysicalDevice.fromMap(id, map);
              } else if (entry.key.startsWith('device_secrets/')) {
                final id = entry.key.split('/')[1];
                final secretMap = (entry.value as Map).cast<dynamic, dynamic>();
                secretsTable[id] = secretMap['claimTokenHash'].toString();
              } else if (entry.key.startsWith('device_serials/')) {
                final serial = entry.key.split('/')[1];
                serialsTable[serial] = entry.value.toString();
              }
            }
          },
          fetchInventoryOverride: () async => registryTable.values.toList(),
          statusUpdateOverride: (deviceId, updates) async {
            final current = registryTable[deviceId]!;
            final nextStatus = DeviceClaimStatus.fromString(
              updates['device_registry/$deviceId/claimStatus']?.toString(),
            );
            registryTable[deviceId] = current.copyWith(claimStatus: nextStatus);
          },
        );

        // 1) Admin provisions device A (for happy path) and device B (for disable/revoke tests).
        final provisionedA = await provisioning.provisionDevice(
          inventoryLabel: 'Kitchen Outlet 1',
          deviceType: ScaleDeviceType.socket,
          hardwareModel: 'ScaleVision-Socket-2G',
          serialNumber: 'SN-P4-A',
          gangCount: 2,
          capabilities: const DeviceCapabilities(
            relayControl: true,
            electricityMonitoring: true,
            voltageMonitoring: true,
          ),
          gangSpecs: const <String, GangSpec>{
            'gang_1': GangSpec(
              gangId: 'gang_1',
              gangNumber: 1,
              hasRelay: true,
              hasMonitoring: true,
              sensorType: GangSensorType.pzem004t,
            ),
            'gang_2': GangSpec(
              gangId: 'gang_2',
              gangNumber: 2,
              hasRelay: true,
              hasMonitoring: true,
              sensorType: GangSensorType.pzem004t,
            ),
          },
        );

        final provisionedB = await provisioning.provisionDevice(
          inventoryLabel: 'Disabled Unit B',
          deviceType: ScaleDeviceType.switchDevice,
          hardwareModel: 'ScaleVision-2G',
          serialNumber: 'SN-P4-B',
          gangCount: 2,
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

        // Household provider setup (house_demo).
        final auth = AuthService(firebaseEnabled: false);
        final relay = RelayControlService(firebaseEnabled: false);
        final roomSvc = RoomService(firebaseEnabled: false);
        final deviceProvider = DeviceProvider(
          authService: auth,
          registryService: serverRegistry,
          relayService: relay,
          roomService: roomSvc,
        );

        // 2) Scan provisionedA QR via Phase 3 lookupDeviceForQr.
        final lookupA = await deviceProvider.lookupDeviceForQr(
          provisionedA.claimQrUri,
        );
        expect(lookupA.physicalDevice.deviceId, provisionedA.device.deviceId);
        expect(lookupA.physicalDevice.gangCount, 2);

        // 3) Household registers device with custom name & room & gang labels.
        await deviceProvider.registerDevice(
          device: lookupA.physicalDevice,
          customName: 'Kitchen PZEM Socket',
          roomId: 'room_kitchen',
          gangs: const <String, GangConfig>{
            'gang_1': GangConfig(gangId: 'gang_1', customName: 'Rice Cooker'),
            'gang_2': GangConfig(gangId: 'gang_2', customName: 'Kettle'),
          },
          claimTokenHash: lookupA.claimTokenHash,
        );

        // Trusted PhysicalDevice gangSpecs remained immutable on registry; claim succeeded.
        final claimedRecord = registryTable[provisionedA.device.deviceId]!;
        expect(claimedRecord.claimStatus, DeviceClaimStatus.claimed);
        expect(claimedRecord.ownerHouseId, 'house_demo');
        expect(
          claimedRecord.gangSpecs['gang_1']?.sensorType,
          GangSensorType.pzem004t,
        );

        // Second household trying same QR is blocked as alreadyClaimedByOther.
        await expectLater(
          () {
            serverRegistry.validateClaimEligibility(
              device: claimedRecord,
              houseId: 'house_other',
            );
          },
          throwsA(
            isA<DeviceRegistrationException>().having(
              (e) => e.code,
              'code',
              DeviceRegistrationErrorCode.alreadyClaimedByOther,
            ),
          ),
        );

        // 4) Disabled device cannot be scanned/claimed by household.
        await provisioning.updateDeviceStatus(
          device: provisionedB.device,
          targetStatus: DeviceClaimStatus.disabled,
        );
        await expectLater(
          deviceProvider.lookupDeviceForQr(provisionedB.claimQrUri),
          throwsA(
            isA<DeviceRegistrationException>().having(
              (e) => e.code,
              'code',
              DeviceRegistrationErrorCode.disabled,
            ),
          ),
        );

        // Re-enabling returns it to unclaimed; revoking blocks it permanently.
        final reEnabledB = await provisioning.updateDeviceStatus(
          device: registryTable[provisionedB.device.deviceId]!,
          targetStatus: DeviceClaimStatus.unclaimed,
        );
        expect(reEnabledB.claimStatus, DeviceClaimStatus.unclaimed);

        await provisioning.updateDeviceStatus(
          device: reEnabledB,
          targetStatus: DeviceClaimStatus.revoked,
        );
        await expectLater(
          deviceProvider.lookupDeviceForQr(provisionedB.claimQrUri),
          throwsA(
            isA<DeviceRegistrationException>().having(
              (e) => e.code,
              'code',
              DeviceRegistrationErrorCode.revoked,
            ),
          ),
        );

        // Cannot re-enable a revoked device.
        await expectLater(
          provisioning.updateDeviceStatus(
            device: registryTable[provisionedB.device.deviceId]!,
            targetStatus: DeviceClaimStatus.unclaimed,
          ),
          throwsA(
            isA<DeviceProvisioningException>().having(
              (e) => e.code,
              'code',
              DeviceProvisioningErrorCode.invalidStateTransition,
            ),
          ),
        );

        deviceProvider.dispose();
        conn.dispose();
        serverRegistry.dispose();
        roomSvc.dispose();
        relay.dispose();
      },
    );

    test(
      'offline scan of provisioned QR saves pending verification and blocks claim if disabled before reconnect, then claims cleanly when valid without duplicates',
      () async {
        final connCtrl = StreamController<List<ConnectivityResult>>.broadcast();
        var currentConn = <ConnectivityResult>[ConnectivityResult.none];

        final connectivity = ConnectivityService(
          checkConnectivityOverride: () async => currentConn,
          onConnectivityChangedOverride: connCtrl.stream,
        );
        await connectivity.start();

        var remoteStatus = DeviceClaimStatus.unclaimed;
        const deviceId = 'SV-SW2-OFFP4';
        const token = 'fedcba9876543210fedcba9876543210';
        final expectedHash = ClaimTokenHasher.hashToken(token);

        final registry = DeviceRegistryService(
          firebaseEnabled: true,
          fetchPhysicalDeviceOverride: (id) async => PhysicalDevice(
            deviceId: id,
            serialNumber: 'SN-OFFP4',
            deviceType: ScaleDeviceType.switchDevice,
            hardwareModel: 'ScaleVision-2G',
            hardwareVersion: '1.0',
            gangCount: 2,
            claimStatus: remoteStatus,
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
          atomicMultiPathUpdateOverride: (updates) async {
            if (updates['device_registry/$deviceId/claimProofHash'] !=
                    expectedHash ||
                remoteStatus != DeviceClaimStatus.unclaimed) {
              throw Exception('PERMISSION_DENIED: permission-denied');
            }
            remoteStatus = DeviceClaimStatus.claimed;
          },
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
        final auth = AuthService(firebaseEnabled: false);
        final relay = RelayControlService(firebaseEnabled: false);
        final provider = DeviceProvider(
          authService: auth,
          registryService: registry,
          relayService: relay,
          roomService: roomSvc,
          repository: repo,
        );

        final qrUri = Uri(
          scheme: QrPayload.expectedScheme,
          host: QrPayload.expectedHost,
          queryParameters: <String, String>{
            'v': '1',
            'id': deviceId,
            't': token,
            'hint': 'switch',
          },
        ).toString();

        // Scan offline -> saved to SQLite pending_registrations only.
        await expectLater(
          provider.lookupDeviceForQr(qrUri),
          throwsA(
            isA<DeviceRegistrationException>().having(
              (e) => e.code,
              'code',
              DeviceRegistrationErrorCode.offlinePending,
            ),
          ),
        );
        expect(await dao.getHouseholdDevices('house_demo'), isEmpty);

        // Reconnect: first check disabled rejection on server.
        currentConn = <ConnectivityResult>[ConnectivityResult.wifi];
        connCtrl.add(currentConn);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        remoteStatus = DeviceClaimStatus.disabled;

        await expectLater(
          provider.revalidatePendingRegistration(deviceId),
          throwsA(
            isA<DeviceRegistrationException>().having(
              (e) => e.code,
              'code',
              DeviceRegistrationErrorCode.disabled,
            ),
          ),
        );

        // Re-enable -> revalidation passes and completes claim cleanly without duplicate rows.
        remoteStatus = DeviceClaimStatus.unclaimed;
        final verified = await provider.revalidatePendingRegistration(deviceId);
        final pendingList = await provider.loadPendingRegistrations();
        await provider.registerDevice(
          device: verified,
          customName: 'Bedroom Main Switch',
          gangs: const <String, GangConfig>{
            'gang_1': GangConfig(gangId: 'gang_1', customName: 'Main Light'),
            'gang_2': GangConfig(gangId: 'gang_2', customName: 'Wall Sconce'),
          },
          claimTokenHash: pendingList.single.claimTokenHash,
        );

        final savedDevices = await dao.getHouseholdDevices('house_demo');
        expect(savedDevices.length, 1);
        expect(savedDevices.single.deviceId, deviceId);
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
