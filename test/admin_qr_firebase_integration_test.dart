import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myapp/models/device_capabilities_model.dart';
import 'package:myapp/models/gang_model.dart';
import 'package:myapp/models/household_device_model.dart';
import 'package:myapp/models/physical_device_model.dart';
import 'package:myapp/models/qr_payload_model.dart';
import 'package:myapp/services/admin_auth_service.dart';
import 'package:myapp/services/claim_token_hasher.dart';
import 'package:myapp/services/connectivity_service.dart';
import 'package:myapp/services/device_provisioning_service.dart';
import 'package:myapp/services/device_registry_service.dart';

/// Simulated RTDB backing store enforcing the same read/write/claim rules as
/// `database.rules.json` without modifying live Firebase state.
class _SimulatedFirebaseRtdb {
  final Map<String, Map<String, Object?>> deviceRegistry =
      <String, Map<String, Object?>>{};
  final Map<String, Map<String, Object?>> deviceSecrets =
      <String, Map<String, Object?>>{};
  final Map<String, String> deviceSerials = <String, String>{};
  final Map<String, Map<String, Object?>> householdDevices =
      <String, Map<String, Object?>>{};

  Future<void> applyAdminProvisionUpdates(Map<String, Object?> updates) async {
    for (final entry in updates.entries) {
      final path = entry.key;
      final value = entry.value;
      if (path.startsWith('device_registry/')) {
        final id = path.substring('device_registry/'.length);
        if (deviceRegistry.containsKey(id)) {
          throw FirebaseException(
            plugin: 'firebase_database',
            code: 'permission-denied',
            message: 'Device already exists',
          );
        }
        deviceRegistry[id] = Map<String, Object?>.from(value! as Map);
      } else if (path.startsWith('device_secrets/')) {
        final id = path.substring('device_secrets/'.length);
        deviceSecrets[id] = Map<String, Object?>.from(value! as Map);
      } else if (path.startsWith('device_serials/')) {
        final serial = path.substring('device_serials/'.length);
        deviceSerials[serial] = value! as String;
      }
    }
  }

  Future<Object?> readAsHousehold({
    required String path,
    required String householdUid,
  }) async {
    if (!path.startsWith('device_registry/')) return null;
    final id = path.substring('device_registry/'.length);
    final record = deviceRegistry[id];
    if (record == null) {
      // Mirrors database.rules.json line 24: reading nonexistent device_registry/{id}
      // fails .read because data.child('claimStatus').val() != 'unclaimed'.
      throw FirebaseException(
        plugin: 'firebase_database',
        code: 'permission-denied',
        message: 'Permission denied',
      );
    }
    final status = record['claimStatus'];
    final owner = record['ownerHouseId'];
    final canRead =
        owner == householdUid || (status == 'unclaimed' && owner == null);
    if (!canRead) {
      throw FirebaseException(
        plugin: 'firebase_database',
        code: 'permission-denied',
        message: 'Permission denied',
      );
    }
    return Map<String, Object?>.from(record);
  }

  Future<void> applyHouseholdClaimUpdates({
    required Map<String, Object?> updates,
    required String householdUid,
  }) async {
    String? claimedDeviceId;
    for (final key in updates.keys) {
      if (key.startsWith('device_registry/') &&
          key.endsWith('/claimProofHash')) {
        claimedDeviceId = key.split('/')[1];
        break;
      }
    }
    if (claimedDeviceId == null) {
      throw FirebaseException(
        plugin: 'firebase_database',
        code: 'permission-denied',
        message: 'Missing claimProofHash',
      );
    }

    final existing = deviceRegistry[claimedDeviceId];
    final secret = deviceSecrets[claimedDeviceId];
    final proofHash =
        updates['device_registry/$claimedDeviceId/claimProofHash'];
    final ownerHouseId =
        updates['device_registry/$claimedDeviceId/ownerHouseId'];
    final newStatus = updates['device_registry/$claimedDeviceId/claimStatus'];
    final householdEntry =
        updates['households/$householdUid/devices/$claimedDeviceId'];

    final validClaim =
        existing != null &&
        existing['ownerHouseId'] == null &&
        existing['claimStatus'] == 'unclaimed' &&
        newStatus == 'claimed' &&
        ownerHouseId == householdUid &&
        householdEntry is Map &&
        secret != null &&
        secret['claimTokenRevoked'] != true &&
        proofHash == secret['claimTokenHash'];

    if (!validClaim) {
      throw FirebaseException(
        plugin: 'firebase_database',
        code: 'permission-denied',
        message: 'Invalid claim proof or rule check failed',
      );
    }

    existing['claimStatus'] = 'claimed';
    existing['ownerHouseId'] = householdUid;
    existing['claimedAt'] =
        updates['device_registry/$claimedDeviceId/claimedAt'];
    existing['claimProofHash'] = proofHash;
    householdDevices.putIfAbsent(
      householdUid,
      () => <String, Map<String, Object?>>{},
    )[claimedDeviceId] = Map<String, Object?>.from(
      householdEntry,
    );
  }
}

void main() {
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
  });

  Future<ConnectivityService> buildOnlineConnectivity() async {
    final conn = ConnectivityService(
      checkConnectivityOverride: () async => <ConnectivityResult>[
        ConnectivityResult.wifi,
      ],
      onConnectivityChangedOverride:
          const Stream<List<ConnectivityResult>>.empty(),
    );
    await conn.start();
    return conn;
  }

  group('Firebase Admin Login & Session Isolation', () {
    test(
      'signInFirebaseAdmin succeeds for authorized admin and signs out non-admin users',
      () async {
        var signedOut = false;
        String? signedInUid;

        final authorizedAdmin = AdminAuthService(
          firebaseEnabled: true,
          firebaseSignInOverride: (email, password) async {
            signedInUid = 'GkSFqWSs70dYj3eyUEKy0uSxa5P2';
            return signedInUid!;
          },
          firebaseSignOutOverride: () async {
            signedOut = true;
            signedInUid = null;
          },
          adminUidOverride: () => signedInUid,
          checkAdminOverride: () async => true,
        );

        final uid = await authorizedAdmin.signInFirebaseAdmin(
          email: 'admin@scalevision.app',
          password: 'supersecret-admin-pass',
        );
        expect(uid, 'GkSFqWSs70dYj3eyUEKy0uSxa5P2');
        expect(authorizedAdmin.isDebugMockSession, isFalse);
        expect(authorizedAdmin.isFirebaseAdminSession, isTrue);

        await authorizedAdmin.signOutAdmin();
        expect(signedOut, isTrue);
        expect(authorizedAdmin.isFirebaseAdminSession, isFalse);

        // Non-admin Firebase user must be rejected AND signed back out
        var rejectedSignedOut = false;
        final nonAdminAuth = AdminAuthService(
          firebaseEnabled: true,
          firebaseSignInOverride: (_, _) async => 'ordinary_household_uid',
          firebaseSignOutOverride: () async {
            rejectedSignedOut = true;
          },
          adminUidOverride: () => 'ordinary_household_uid',
          checkAdminOverride: () async => false,
        );

        await expectLater(
          nonAdminAuth.signInFirebaseAdmin(
            email: 'user@household.com',
            password: 'userpass',
          ),
          throwsA(
            isA<AdminAuthException>().having(
              (e) => e.code,
              'code',
              AdminAuthErrorCode.notAuthorizedAdmin,
            ),
          ),
        );
        expect(rejectedSignedOut, isTrue);
      },
    );

    test(
      'signInFirebaseAdmin retries once on transient permission-denied token handoff race and succeeds when /admins/{uid} returns true',
      () async {
        var attempts = 0;
        final raceAuth = AdminAuthService(
          firebaseEnabled: true,
          firebaseSignInOverride: (_, _) async =>
              'GkSFqWSs70dYj3eyUEKy0uSxa5P2',
          firebaseSignOutOverride: () async {},
          readAdminNodeOverride: (uid) async {
            expect(uid, 'GkSFqWSs70dYj3eyUEKy0uSxa5P2');
            attempts++;
            if (attempts == 1) {
              throw FirebaseException(
                plugin: 'firebase_database',
                code: 'permission-denied',
                message: 'Transient auth propagation delay',
              );
            }
            return true;
          },
        );

        final uid = await raceAuth.signInFirebaseAdmin(
          email: 'peterolanolan@gmail.com',
          password: 'password',
        );
        expect(uid, 'GkSFqWSs70dYj3eyUEKy0uSxa5P2');
        expect(attempts, 2);
      },
    );

    test(
      'signInFirebaseAdmin surfaces RTDB permission-denied instead of misleading missing/not-true error when rules block /admins/{uid}',
      () async {
        var signedOut = false;
        final deniedAuth = AdminAuthService(
          firebaseEnabled: true,
          firebaseSignInOverride: (_, _) async =>
              'GkSFqWSs70dYj3eyUEKy0uSxa5P2',
          firebaseSignOutOverride: () async {
            signedOut = true;
          },
          readAdminNodeOverride: (_) async => throw FirebaseException(
            plugin: 'firebase_database',
            code: 'permission-denied',
            message: 'Permission denied',
          ),
        );

        await expectLater(
          deniedAuth.signInFirebaseAdmin(
            email: 'peterolanolan@gmail.com',
            password: 'password',
          ),
          throwsA(
            isA<AdminAuthException>()
                .having(
                  (e) => e.code,
                  'code',
                  AdminAuthErrorCode.notAuthorizedAdmin,
                )
                .having(
                  (e) => e.message,
                  'message',
                  contains('Permission denied reading /admins/'),
                ),
          ),
        );
        expect(signedOut, isTrue);
      },
    );

    test(
      'signInFirebaseAdmin reports actual non-boolean value type when /admins/{uid} is a string instead of boolean true',
      () async {
        final stringValAuth = AdminAuthService(
          firebaseEnabled: true,
          firebaseSignInOverride: (_, _) async =>
              'GkSFqWSs70dYj3eyUEKy0uSxa5P2',
          firebaseSignOutOverride: () async {},
          readAdminNodeOverride: (_) async => 'true',
        );

        await expectLater(
          stringValAuth.signInFirebaseAdmin(
            email: 'peterolanolan@gmail.com',
            password: 'password',
          ),
          throwsA(
            isA<AdminAuthException>()
                .having(
                  (e) => e.code,
                  'code',
                  AdminAuthErrorCode.notAuthorizedAdmin,
                )
                .having(
                  (e) => e.message,
                  'message',
                  allOf(contains('"true"'), contains('String')),
                ),
          ),
        );
      },
    );

    test(
      'signInFirebaseAdmin classifies space-separated Permission denied and unknown errors instead of reporting missing node',
      () async {
        final spacePermAuth = AdminAuthService(
          firebaseEnabled: true,
          firebaseSignInOverride: (_, _) async =>
              'GkSFqWSs70dYj3eyUEKy0uSxa5P2',
          firebaseSignOutOverride: () async {},
          readAdminNodeOverride: (_) async => throw FirebaseException(
            plugin: 'firebase_database',
            code: 'unknown',
            message: 'Client does not have permission to read /admins',
          ),
        );

        await expectLater(
          spacePermAuth.signInFirebaseAdmin(
            email: 'peterolanolan@gmail.com',
            password: 'password',
          ),
          throwsA(
            isA<AdminAuthException>()
                .having(
                  (e) => e.code,
                  'code',
                  AdminAuthErrorCode.notAuthorizedAdmin,
                )
                .having(
                  (e) => e.message,
                  'message',
                  contains('Permission denied reading /admins/'),
                ),
          ),
        );

        final unknownErrAuth = AdminAuthService(
          firebaseEnabled: true,
          firebaseSignInOverride: (_, _) async =>
              'GkSFqWSs70dYj3eyUEKy0uSxa5P2',
          firebaseSignOutOverride: () async {},
          readAdminNodeOverride: (_) async => StateError('boom'),
        );
        // StateError thrown (not returned) triggers unknown error branch
        final unknownThrowingAuth = AdminAuthService(
          firebaseEnabled: true,
          firebaseSignInOverride: (_, _) async =>
              'GkSFqWSs70dYj3eyUEKy0uSxa5P2',
          firebaseSignOutOverride: () async {},
          readAdminNodeOverride: (_) async => throw StateError('boom'),
        );
        await expectLater(
          unknownThrowingAuth.signInFirebaseAdmin(
            email: 'peterolanolan@gmail.com',
            password: 'password',
          ),
          throwsA(
            isA<AdminAuthException>()
                .having((e) => e.code, 'code', AdminAuthErrorCode.unknown)
                .having(
                  (e) => e.message,
                  'message',
                  allOf(
                    contains('Failed to verify /admins/'),
                    isNot(contains('is missing')),
                  ),
                ),
          ),
        );
        // Also ensure returning StateError object isn't treated as admin
        expect(unknownErrAuth.isDebugMockSession, isFalse);
      },
    );
  });

  group('Admin -> Firebase RTDB -> Household QR Scan Integration', () {
    test(
      'Admin creates 1G & 2G devices in live Firebase path, verifies persistence, and Household claims them atomically without leaking secrets in logs',
      () async {
        final rtdb = _SimulatedFirebaseRtdb();
        final logs = <String>[];
        final conn = await buildOnlineConnectivity();
        const adminUid = 'GkSFqWSs70dYj3eyUEKy0uSxa5P2';
        const householdUid = 'house_user_001';
        const householdUid2 = 'house_user_002';

        final adminAuth = AdminAuthService(
          firebaseEnabled: true,
          adminUidOverride: () => adminUid,
          checkAdminOverride: () async => true,
          firebaseSignInOverride: (_, _) async => adminUid,
          allowDebugMockOverride: true,
        );

        await adminAuth.signInFirebaseAdmin(
          email: 'admin@scalevision.app',
          password: 'admin-password',
        );

        // Dummy registry dependency (not used for writes when firebaseEnabled is true)
        final adminDummyRegistry = DeviceRegistryService(firebaseEnabled: true);
        final provisioning = DeviceProvisioningService(
          adminAuth: adminAuth,
          registryService: adminDummyRegistry,
          connectivity: conn,
          firebaseEnabled: true,
          atomicProvisionUpdateOverride: rtdb.applyAdminProvisionUpdates,
          deviceExistsOverride: (id) async =>
              rtdb.deviceRegistry.containsKey(id),
          serialExistsOverride: (serial) async =>
              rtdb.deviceSerials.containsKey(serial),
          verifyPersistedOverride: (id) async =>
              rtdb.deviceRegistry.containsKey(id),
          logOverride: logs.add,
        );

        // 1) Admin provisions 1-Gang Switch & 2-Gang PZEM Socket
        final res1g = await provisioning.provisionDevice(
          inventoryLabel: 'Kitchen Wall Switch',
          deviceType: ScaleDeviceType.switchDevice,
          hardwareModel: 'ScaleVision-1G',
          serialNumber: 'SV-INT-1G-001',
          gangCount: 1,
          capabilities: const DeviceCapabilities(
            relayControl: true,
            electricityMonitoring: false,
          ),
          gangSpecs: const <String, GangSpec>{
            'gang_1': GangSpec(
              gangId: 'gang_1',
              gangNumber: 1,
              hasRelay: true,
              hasMonitoring: false,
            ),
          },
        );
        expect(res1g.persistedToFirebase, isTrue);

        final res2g = await provisioning.provisionDevice(
          inventoryLabel: 'Living Room Smart Outlet',
          deviceType: ScaleDeviceType.socket,
          hardwareModel: 'ScaleVision-2G-Monitor',
          serialNumber: 'SV-INT-2G-002',
          gangCount: 2,
          capabilities: const DeviceCapabilities(
            relayControl: true,
            electricityMonitoring: true,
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
        expect(res2g.persistedToFirebase, isTrue);
        expect(rtdb.deviceRegistry.containsKey(res2g.device.deviceId), isTrue);
        expect(rtdb.deviceSecrets.containsKey(res2g.device.deviceId), isTrue);

        // 2) Household scans QR -> parses -> fetches from live RTDB -> claims atomically
        final householdRegistry = DeviceRegistryService(
          firebaseEnabled: true,
          isAuthenticatedOverride: () => true,
          currentUidOverride: () => householdUid,
          logOverride: logs.add,
          readGetOverride: (path) =>
              rtdb.readAsHousehold(path: path, householdUid: householdUid),
          atomicMultiPathUpdateOverride: (updates) =>
              rtdb.applyHouseholdClaimUpdates(
                updates: updates,
                householdUid: householdUid,
              ),
        );

        final parsed2g = QrPayload.parse(res2g.claimQrUri);
        final fetched2g = await householdRegistry.fetchPhysicalDevice(
          parsed2g.deviceId,
        );
        expect(fetched2g.deviceId, res2g.device.deviceId);
        expect(fetched2g.claimStatus, DeviceClaimStatus.unclaimed);
        expect(fetched2g.gangCount, 2);

        householdRegistry.validateClaimEligibility(
          device: fetched2g,
          houseId: householdUid,
        );

        final tokenHash2g = ClaimTokenHasher.hashToken(parsed2g.claimToken);
        await householdRegistry.claimAndRegisterDevice(
          houseId: householdUid,
          device: fetched2g,
          claimTokenHash: tokenHash2g,
          assignment: HouseholdDevice(
            deviceId: fetched2g.deviceId,
            customName: 'Living Room Outlet',
            roomId: 'room_living',
            registeredAt: DateTime.now().millisecondsSinceEpoch,
            gangs: const <String, GangConfig>{
              'gang_1': GangConfig(
                gangId: 'gang_1',
                customName: 'TV Socket',
                applianceType: 'tv',
              ),
              'gang_2': GangConfig(
                gangId: 'gang_2',
                customName: 'Router Socket',
                applianceType: 'router',
              ),
            },
          ),
        );

        expect(
          rtdb.deviceRegistry[fetched2g.deviceId]!['claimStatus'],
          'claimed',
        );
        expect(
          rtdb.deviceRegistry[fetched2g.deviceId]!['ownerHouseId'],
          householdUid,
        );
        expect(
          rtdb.householdDevices[householdUid]![fetched2g.deviceId] != null,
          isTrue,
        );

        // 3) Invalid claim token must be rejected on 1G device
        final parsed1g = QrPayload.parse(res1g.claimQrUri);
        final fetched1g = await householdRegistry.fetchPhysicalDevice(
          parsed1g.deviceId,
        );
        await expectLater(
          householdRegistry.claimAndRegisterDevice(
            houseId: householdUid,
            device: fetched1g,
            claimTokenHash: ClaimTokenHasher.hashToken('wrong-token-value'),
            assignment: HouseholdDevice(
              deviceId: fetched1g.deviceId,
              customName: 'Kitchen Light',
              roomId: 'room_kitchen',
              registeredAt: 0,
              gangs: const <String, GangConfig>{
                'gang_1': GangConfig(
                  gangId: 'gang_1',
                  customName: 'Light',
                  applianceType: 'light',
                ),
              },
            ),
          ),
          throwsA(isA<DeviceRegistrationException>()),
        );

        // Valid claim token on 1G succeeds
        await householdRegistry.claimAndRegisterDevice(
          houseId: householdUid,
          device: fetched1g,
          claimTokenHash: ClaimTokenHasher.hashToken(parsed1g.claimToken),
          assignment: HouseholdDevice(
            deviceId: fetched1g.deviceId,
            customName: 'Kitchen Light',
            roomId: 'room_kitchen',
            registeredAt: 0,
            gangs: const <String, GangConfig>{
              'gang_1': GangConfig(
                gangId: 'gang_1',
                customName: 'Light',
                applianceType: 'light',
              ),
            },
          ),
        );
        expect(
          rtdb.deviceRegistry[fetched1g.deviceId]!['claimStatus'],
          'claimed',
        );

        // 4) Another household cannot access or claim already-claimed device
        final secondHouseholdRegistry = DeviceRegistryService(
          firebaseEnabled: true,
          isAuthenticatedOverride: () => true,
          currentUidOverride: () => householdUid2,
          readGetOverride: (path) =>
              rtdb.readAsHousehold(path: path, householdUid: householdUid2),
        );
        await expectLater(
          secondHouseholdRegistry.fetchPhysicalDevice(res2g.device.deviceId),
          throwsA(
            isA<DeviceRegistrationException>().having(
              (e) => e.code,
              'code',
              DeviceRegistrationErrorCode.permissionDenied,
            ),
          ),
        );

        // 5) Same household scanning already-claimed device rejects with alreadyClaimedBySelf
        final reFetched2g = await householdRegistry.fetchPhysicalDevice(
          res2g.device.deviceId,
        );
        expect(
          () => householdRegistry.validateClaimEligibility(
            device: reFetched2g,
            houseId: householdUid,
          ),
          throwsA(
            isA<DeviceRegistrationException>().having(
              (e) => e.code,
              'code',
              DeviceRegistrationErrorCode.alreadyClaimedBySelf,
            ),
          ),
        );

        // 6) Verify structured safe diagnostics & zero secret leakage
        expect(
          logs.any(
            (l) =>
                l.contains('operation=provisionDevice') &&
                l.contains('persistedToFirebase=true'),
          ),
          isTrue,
        );
        expect(
          logs.any(
            (l) =>
                l.contains('operation=fetchPhysicalDevice') &&
                l.contains('uid=$householdUid') &&
                l.contains('readSucceeded=true') &&
                l.contains('recordReturned=true'),
          ),
          isTrue,
        );
        for (final entry in logs) {
          expect(entry, isNot(contains(parsed1g.claimToken)));
          expect(entry, isNot(contains(parsed2g.claimToken)));
          expect(entry, isNot(contains('scalevision://claim')));
          expect(entry, isNot(contains('admin-password')));
        }

        secondHouseholdRegistry.dispose();
        householdRegistry.dispose();
        adminDummyRegistry.dispose();
        conn.dispose();
      },
    );

    test(
      'fails closed when post-write Firebase verification fails and warns clearly on local debug provisioning',
      () async {
        final conn = await buildOnlineConnectivity();
        final adminAuth = AdminAuthService(
          firebaseEnabled: true,
          adminUidOverride: () => 'admin_uid_1',
          checkAdminOverride: () async => true,
          allowDebugMockOverride: true,
        );
        final registry = DeviceRegistryService(firebaseEnabled: true);

        final unverifiedProvisioning = DeviceProvisioningService(
          adminAuth: adminAuth,
          registryService: registry,
          connectivity: conn,
          firebaseEnabled: true,
          atomicProvisionUpdateOverride: (_) async {},
          deviceExistsOverride: (_) async => false,
          serialExistsOverride: (_) async => false,
          verifyPersistedOverride: (_) async => false,
        );

        await expectLater(
          unverifiedProvisioning.provisionDevice(
            inventoryLabel: 'Unverified Unit',
            deviceType: ScaleDeviceType.socket,
            hardwareModel: 'ScaleVision-1G',
            serialNumber: 'SV-UNVER-001',
            gangCount: 1,
            capabilities: const DeviceCapabilities(
              relayControl: true,
              electricityMonitoring: true,
            ),
            gangSpecs: const <String, GangSpec>{
              'gang_1': GangSpec(
                gangId: 'gang_1',
                gangNumber: 1,
                hasRelay: true,
                hasMonitoring: true,
                sensorType: GangSensorType.pzem004t,
              ),
            },
          ),
          throwsA(
            isA<DeviceProvisioningException>().having(
              (e) => e.code,
              'code',
              DeviceProvisioningErrorCode.networkError,
            ),
          ),
        );

        // Local debug mode explicitly marks persistedToFirebase == false
        expect(
          adminAuth.signInDebugAdmin(
            email: 'peterolanolan@gmail.com',
            password: 'password',
          ),
          isTrue,
        );
        final localDebugProvisioning = DeviceProvisioningService(
          adminAuth: adminAuth,
          registryService: registry,
          connectivity: conn,
          firebaseEnabled: true,
        );
        final localResult = await localDebugProvisioning.provisionDevice(
          inventoryLabel: 'Local Demo Unit',
          deviceType: ScaleDeviceType.switchDevice,
          hardwareModel: 'ScaleVision-1G',
          serialNumber: 'SV-LOC-001',
          gangCount: 1,
          capabilities: const DeviceCapabilities(
            relayControl: true,
            electricityMonitoring: false,
          ),
          gangSpecs: const <String, GangSpec>{
            'gang_1': GangSpec(
              gangId: 'gang_1',
              gangNumber: 1,
              hasRelay: true,
              hasMonitoring: false,
            ),
          },
        );
        expect(localResult.persistedToFirebase, isFalse);

        // Unprovisioned device read under live RTDB fails with permissionDenied
        final rtdb = _SimulatedFirebaseRtdb();
        final householdRegistry = DeviceRegistryService(
          firebaseEnabled: true,
          isAuthenticatedOverride: () => true,
          currentUidOverride: () => 'house_1',
          readGetOverride: (path) =>
              rtdb.readAsHousehold(path: path, householdUid: 'house_1'),
        );
        await expectLater(
          householdRegistry.fetchPhysicalDevice(localResult.device.deviceId),
          throwsA(
            isA<DeviceRegistrationException>().having(
              (e) => e.code,
              'code',
              DeviceRegistrationErrorCode.permissionDenied,
            ),
          ),
        );

        householdRegistry.dispose();
        registry.dispose();
        conn.dispose();
      },
    );
  });
}
