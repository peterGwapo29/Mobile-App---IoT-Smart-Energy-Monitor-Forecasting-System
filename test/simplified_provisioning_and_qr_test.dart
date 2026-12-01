import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myapp/data/local_database.dart';
import 'package:myapp/data/local_device_dao.dart';
import 'package:myapp/models/device_capabilities_model.dart';
import 'package:myapp/models/gang_model.dart';
import 'package:myapp/models/household_device_model.dart';
import 'package:myapp/models/physical_device_model.dart';
import 'package:myapp/models/qr_payload_model.dart';
import 'package:myapp/models/relay_command_model.dart';
import 'package:myapp/providers/admin_provisioning_provider.dart';
import 'package:myapp/providers/device_provider.dart';
import 'package:myapp/screens/admin/admin_create_device_screen.dart';
import 'package:myapp/screens/admin/admin_qr_label_screen.dart';
import 'package:myapp/screens/registration/device_setup_screen.dart';
import 'package:myapp/services/admin_auth_service.dart';
import 'package:myapp/services/auth_service.dart';
import 'package:myapp/services/claim_token_hasher.dart';
import 'package:myapp/services/connectivity_service.dart';
import 'package:myapp/services/device_capability_resolver.dart';
import 'package:myapp/services/device_provisioning_service.dart';
import 'package:myapp/services/device_registry_service.dart';
import 'package:myapp/services/qr_label_exporter.dart';
import 'package:myapp/services/relay_control_service.dart';
import 'package:myapp/services/relay_routing_adapter.dart';
import 'package:myapp/services/room_service.dart';
import 'package:myapp/widgets/device_card.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _InMemoryRtdbBridge {
  final Map<String, Map<String, Object?>> deviceRegistry =
      <String, Map<String, Object?>>{};
  final Map<String, Map<String, Object?>> deviceSecrets =
      <String, Map<String, Object?>>{};
  final Map<String, String> deviceSerials = <String, String>{};
  final Map<String, Map<String, Object?>> householdDevices =
      <String, Map<String, Object?>>{};

  bool failAdminWrite = false;
  bool verifyAfterWrite = true;

  Future<void> applyAdminUpdate(Map<String, Object?> updates) async {
    if (failAdminWrite) {
      throw FirebaseException(
        plugin: 'firebase_database',
        code: 'network-error',
        message: 'Simulated RTDB write failure',
      );
    }
    for (final entry in updates.entries) {
      final path = entry.key;
      final value = entry.value;
      if (path.startsWith('device_registry/')) {
        final id = path.substring('device_registry/'.length);
        deviceRegistry[id] = Map<String, Object?>.from(value! as Map);
      } else if (path.startsWith('device_secrets/')) {
        final id = path.substring('device_secrets/'.length);
        deviceSecrets[id] = Map<String, Object?>.from(value! as Map);
      } else if (path.startsWith('device_serials/')) {
        final serial = path.substring('device_serials/'.length);
        if (value == null) {
          deviceSerials.remove(serial);
        } else {
          deviceSerials[serial] = value as String;
        }
      }
    }
  }

  List<PhysicalDevice> listDevices() {
    return deviceRegistry.entries
        .map((e) => PhysicalDevice.fromMap(e.key, e.value))
        .toList();
  }

  Future<Object?> readAsHousehold({
    required String path,
    required String houseId,
  }) async {
    if (!path.startsWith('device_registry/')) return null;
    final id = path.substring('device_registry/'.length);
    final raw = deviceRegistry[id];
    if (raw == null) {
      throw FirebaseException(
        plugin: 'firebase_database',
        code: 'permission-denied',
        message: 'Permission denied',
      );
    }
    final status = raw['claimStatus'];
    final owner = raw['ownerHouseId'];
    final allowed =
        owner == houseId || (status == 'unclaimed' && owner == null);
    if (!allowed) {
      throw FirebaseException(
        plugin: 'firebase_database',
        code: 'permission-denied',
        message: 'Permission denied',
      );
    }
    return Map<String, Object?>.from(raw);
  }

  Future<void> applyHouseholdClaim({
    required Map<String, Object?> updates,
    required String houseId,
  }) async {
    String? deviceId;
    for (final k in updates.keys) {
      if (k.startsWith('device_registry/') && k.endsWith('/claimProofHash')) {
        deviceId = k.split('/')[1];
        break;
      }
    }
    if (deviceId == null) {
      throw FirebaseException(
        plugin: 'firebase_database',
        code: 'permission-denied',
        message: 'Missing claimProofHash',
      );
    }
    final reg = deviceRegistry[deviceId];
    final secret = deviceSecrets[deviceId];
    final proof = updates['device_registry/$deviceId/claimProofHash'];
    final newStatus = updates['device_registry/$deviceId/claimStatus'];
    final newOwner = updates['device_registry/$deviceId/ownerHouseId'];
    final householdEntry = updates['households/$houseId/devices/$deviceId'];
    final ok =
        reg != null &&
        reg['ownerHouseId'] == null &&
        reg['claimStatus'] == 'unclaimed' &&
        newStatus == 'claimed' &&
        newOwner == houseId &&
        householdEntry is Map &&
        secret != null &&
        secret['claimTokenRevoked'] != true &&
        proof == secret['claimTokenHash'];
    if (!ok) {
      throw FirebaseException(
        plugin: 'firebase_database',
        code: 'permission-denied',
        message: 'Claim rule validation failed',
      );
    }
    reg['claimStatus'] = 'claimed';
    reg['ownerHouseId'] = houseId;
    reg['claimedAt'] = updates['device_registry/$deviceId/claimedAt'];
    reg['claimProofHash'] = proof;
    householdDevices.putIfAbsent(
      houseId,
      () => <String, Map<String, Object?>>{},
    )[deviceId] = Map<String, Object?>.from(
      householdEntry,
    );
  }
}

void main() {
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues(<String, Object>{});
    sqfliteFfiInit();
  });

  Future<ConnectivityService> onlineConn() async {
    final c = ConnectivityService(
      checkConnectivityOverride: () async => <ConnectivityResult>[
        ConnectivityResult.wifi,
      ],
      onConnectivityChangedOverride:
          const Stream<List<ConnectivityResult>>.empty(),
    );
    await c.start();
    return c;
  }

  group('Simplified Provision Physical Device Form UI', () {
    testWidgets(
      'displays ONLY the 5 required inputs + Submit button, preserves Sensor UIDs across Gang Count changes, and validates Sensor UIDs',
      (WidgetTester tester) async {
        final conn = await onlineConn();
        final adminAuth = AdminAuthService(
          firebaseEnabled: true,
          checkAdminOverride: () async => true,
          adminUidOverride: () => 'admin_1',
        );
        final registry = DeviceRegistryService(firebaseEnabled: false);
        final provisioning = DeviceProvisioningService(
          adminAuth: adminAuth,
          registryService: registry,
          connectivity: conn,
          firebaseEnabled: false,
        );
        final adminProvider = AdminProvisioningProvider(
          adminAuthService: adminAuth,
          provisioningService: provisioning,
          labelExporter: QrLabelExporter(),
        );
        await adminProvider.refreshAdminStatus();

        await tester.pumpWidget(
          ChangeNotifierProvider<AdminProvisioningProvider>.value(
            value: adminProvider,
            child: const MaterialApp(home: AdminCreateDeviceScreen()),
          ),
        );
        await tester.pumpAndSettle();

        // Only requested inputs appear; removed fields must NOT exist.
        expect(find.text('Device Title'), findsOneWidget);
        expect(find.text('Device Type'), findsOneWidget);
        expect(find.text('Serial Number / Device UID'), findsOneWidget);
        expect(find.text('Gang Count'), findsOneWidget);
        expect(find.text('Gang 1 Sensor UID'), findsOneWidget);
        expect(find.text('Submit'), findsOneWidget);

        expect(find.text('Relay Control'), findsNothing);
        expect(find.text('Electricity Monitoring'), findsNothing);
        expect(find.text('Hardware Model'), findsNothing);
        expect(find.text('Firmware Version (optional)'), findsNothing);
        expect(find.text('Hardware Notes (optional)'), findsNothing);
        expect(find.text('Hardware Presets'), findsNothing);

        // Device Type dropdown has ONLY Socket and Switch (no Hybrid).
        await tester.tap(find.byKey(const ValueKey('provision_device_type')));
        await tester.pumpAndSettle();
        expect(find.text('Socket'), findsWidgets);
        expect(find.text('Switch'), findsWidgets);
        expect(find.text('Hybrid Device'), findsNothing);
        await tester.tap(find.text('Socket').last);
        await tester.pumpAndSettle();

        // Gang Count dropdown supports 1, 2, 3 Gangs only.
        final gangCountDropdown = find.byKey(
          const ValueKey('provision_gang_count'),
        );
        await tester.ensureVisible(gangCountDropdown);
        await tester.tap(gangCountDropdown);
        await tester.pumpAndSettle();
        expect(find.text('1 Gang'), findsWidgets);
        expect(find.text('2 Gangs'), findsWidgets);
        expect(find.text('3 Gangs'), findsWidgets);
        expect(find.text('4 Gangs'), findsNothing);
        await tester.tap(find.text('3 Gangs').last);
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('gang_sensor_uid_1')), findsOneWidget);
        expect(find.byKey(const ValueKey('gang_sensor_uid_2')), findsOneWidget);
        expect(find.byKey(const ValueKey('gang_sensor_uid_3')), findsOneWidget);

        // Enter values and test preservation when switching 3 -> 2 -> 3, then back to 2.
        await tester.ensureVisible(
          find.byKey(const ValueKey('provision_device_title')),
        );
        await tester.enterText(
          find.byKey(const ValueKey('provision_device_title')),
          'ScaleVision Living Socket',
        );
        await tester.ensureVisible(
          find.byKey(const ValueKey('provision_serial_number')),
        );
        await tester.enterText(
          find.byKey(const ValueKey('provision_serial_number')),
          'SV-OUT-000001',
        );
        await tester.ensureVisible(
          find.byKey(const ValueKey('gang_sensor_uid_1')),
        );
        await tester.enterText(
          find.byKey(const ValueKey('gang_sensor_uid_1')),
          'PZEM-001',
        );
        await tester.ensureVisible(
          find.byKey(const ValueKey('gang_sensor_uid_2')),
        );
        await tester.enterText(
          find.byKey(const ValueKey('gang_sensor_uid_2')),
          'PZEM-002',
        );
        await tester.ensureVisible(
          find.byKey(const ValueKey('gang_sensor_uid_3')),
        );
        await tester.enterText(
          find.byKey(const ValueKey('gang_sensor_uid_3')),
          'PZEM-003',
        );

        await tester.ensureVisible(
          find.byKey(const ValueKey('provision_device_title')),
        );
        await tester.pumpAndSettle();
        await tester.ensureVisible(gangCountDropdown);
        await tester.pumpAndSettle();
        await tester.tap(gangCountDropdown);
        await tester.pumpAndSettle();
        await tester.tap(find.text('2 Gangs').last);
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('gang_sensor_uid_3')), findsNothing);
        expect(
          tester
              .widget<TextFormField>(
                find.byKey(const ValueKey('gang_sensor_uid_1')),
              )
              .controller
              ?.text,
          'PZEM-001',
        );
        expect(
          tester
              .widget<TextFormField>(
                find.byKey(const ValueKey('gang_sensor_uid_2')),
              )
              .controller
              ?.text,
          'PZEM-002',
        );

        // Duplicate Sensor UID in form must fail validation cleanly.
        await tester.ensureVisible(
          find.byKey(const ValueKey('gang_sensor_uid_2')),
        );
        await tester.enterText(
          find.byKey(const ValueKey('gang_sensor_uid_2')),
          'PZEM-001',
        );
        final submitBtn = find.byKey(const ValueKey('provision_submit_button'));
        await tester.ensureVisible(submitBtn);
        await tester.tap(submitBtn);
        await tester.pumpAndSettle();
        expect(find.text('Duplicate Sensor UID with Gang 1.'), findsOneWidget);

        // Sensor UID matching parent Device UID must fail validation cleanly.
        await tester.ensureVisible(
          find.byKey(const ValueKey('gang_sensor_uid_2')),
        );
        await tester.enterText(
          find.byKey(const ValueKey('gang_sensor_uid_2')),
          'SV-OUT-000001',
        );
        await tester.ensureVisible(submitBtn);
        await tester.tap(submitBtn);
        await tester.pumpAndSettle();
        expect(
          find.text('Sensor UID must differ from Serial Number / Device UID.'),
          findsOneWidget,
        );

        // Fix Gang 2 Sensor UID and submit -> opens AdminQrLabelScreen.
        await tester.ensureVisible(
          find.byKey(const ValueKey('gang_sensor_uid_2')),
        );
        await tester.enterText(
          find.byKey(const ValueKey('gang_sensor_uid_2')),
          'PZEM-002',
        );
        await tester.ensureVisible(submitBtn);
        await tester.tap(submitBtn);
        await tester.pumpAndSettle();
        expect(find.byType(AdminQrLabelScreen), findsOneWidget);

        final provisioned = adminProvider.devices.single;
        expect(provisioned.deviceType, ScaleDeviceType.socket);
        expect(provisioned.gangCount, 2);
        expect(provisioned.capabilities.relayControl, isFalse);
        expect(provisioned.capabilities.electricityMonitoring, isTrue);
        expect(provisioned.gangSpecs['gang_1']?.hasRelay, isFalse);
        expect(
          provisioned.gangSpecs['gang_1']?.monitoringSerialNumber,
          'PZEM-001',
        );
        expect(
          provisioned.gangSpecs['gang_2']?.monitoringSerialNumber,
          'PZEM-002',
        );

        adminProvider.dispose();
        registry.dispose();
        conn.dispose();
      },
    );
  });

  group('All 6 Matrix Cases + Firebase RTDB -> QR Scan -> Display & Routing', () {
    test(
      'provisions Socket 1G/2G/3G & Switch 1G/2G/3G to simulated RTDB, blocks duplicates & failed writes, claims via QR, and caches Sensor UIDs in SQLite v4',
      () async {
        final rtdb = _InMemoryRtdbBridge();
        final conn = await onlineConn();
        const adminUid = 'admin_uid_matrix';
        const houseUid = 'house_matrix_001';

        final tempDir = await Directory.systemTemp.createTemp(
          'sv_simplified_qr_',
        );
        final localDb = LocalDatabase(
          databaseFactoryOverride: databaseFactoryFfi,
          databasePathOverride: p.join(tempDir.path, 'sv_matrix.db'),
        );
        expect(await localDb.initialize(), isTrue);
        final dao = LocalDeviceDao(localDb);

        final adminAuth = AdminAuthService(
          firebaseEnabled: true,
          adminUidOverride: () => adminUid,
          checkAdminOverride: () async => true,
        );
        final provisioning = DeviceProvisioningService(
          adminAuth: adminAuth,
          registryService: DeviceRegistryService(firebaseEnabled: true),
          connectivity: conn,
          firebaseEnabled: true,
          atomicProvisionUpdateOverride: rtdb.applyAdminUpdate,
          deviceExistsOverride: (id) async =>
              rtdb.deviceRegistry.containsKey(id),
          serialExistsOverride: (serial) async =>
              rtdb.deviceSerials.containsKey(serial),
          fetchInventoryOverride: () async => rtdb.listDevices(),
          verifyPersistedOverride: (id) async =>
              rtdb.verifyAfterWrite && rtdb.deviceRegistry.containsKey(id),
        );

        final householdRegistry = DeviceRegistryService(
          firebaseEnabled: true,
          isAuthenticatedOverride: () => true,
          currentUidOverride: () => houseUid,
          readGetOverride: (path) =>
              rtdb.readAsHousehold(path: path, houseId: houseUid),
          atomicMultiPathUpdateOverride: (updates) =>
              rtdb.applyHouseholdClaim(updates: updates, houseId: houseUid),
        );

        final combinations = <({ScaleDeviceType type, int gangs})>[
          (type: ScaleDeviceType.socket, gangs: 1),
          (type: ScaleDeviceType.socket, gangs: 2),
          (type: ScaleDeviceType.socket, gangs: 3),
          (type: ScaleDeviceType.switchDevice, gangs: 1),
          (type: ScaleDeviceType.switchDevice, gangs: 2),
          (type: ScaleDeviceType.switchDevice, gangs: 3),
        ];

        var sensorSeq = 1;
        for (var idx = 0; idx < combinations.length; idx++) {
          final c = combinations[idx];
          final serial =
              'SV-${c.type.wireValue.toUpperCase()}-${c.gangs}G-0$idx';
          final title = '${c.type.displayLabel} ${c.gangs}G #$idx';
          final gangSpecs = <String, GangSpec>{};
          for (var g = 1; g <= c.gangs; g++) {
            final sensorUid = 'PZEM-M-${sensorSeq.toString().padLeft(3, '0')}';
            sensorSeq++;
            gangSpecs['gang_$g'] = GangSpec(
              gangId: 'gang_$g',
              gangNumber: g,
              // Intentionally pass reversed capabilities to test automatic resolver.
              hasRelay: c.type == ScaleDeviceType.socket,
              hasMonitoring: false,
              monitoringSerialNumber: sensorUid,
            );
          }

          final result = await provisioning.provisionDevice(
            inventoryLabel: title,
            deviceType: c.type,
            serialNumber: serial,
            gangCount: c.gangs,
            gangSpecs: gangSpecs,
            requireSensorUids: true,
          );
          expect(result.persistedToFirebase, isTrue);

          // Automatic capabilities verified regardless of caller input.
          final expectedRelay = c.type == ScaleDeviceType.switchDevice;
          expect(result.device.capabilities.relayControl, expectedRelay);
          expect(result.device.capabilities.electricityMonitoring, isTrue);
          for (final spec in result.device.orderedGangSpecs) {
            expect(spec.hasRelay, expectedRelay);
            expect(spec.hasMonitoring, isTrue);
            expect(spec.monitoringSerialNumber, startsWith('PZEM-M-'));
          }

          // Parse single parent QR & execute Household lookup + claim.
          final qr = QrPayload.parse(result.claimQrUri);
          expect(qr.deviceId, result.device.deviceId);
          expect(
            result.claimQrUri,
            isNot(contains(ClaimTokenHasher.hashToken(qr.claimToken))),
          );

          final lookedUp = await householdRegistry.fetchPhysicalDevice(
            qr.deviceId,
          );
          householdRegistry.validateClaimEligibility(
            device: lookedUp,
            houseId: houseUid,
          );

          final assignment = HouseholdDevice(
            deviceId: lookedUp.deviceId,
            customName: title,
            registeredAt: DateTime.now().millisecondsSinceEpoch,
            gangs: <String, GangConfig>{
              for (final spec in lookedUp.orderedGangSpecs)
                spec.gangId: GangConfig(
                  gangId: spec.gangId,
                  customName: spec.gangName ?? 'Gang ${spec.gangNumber}',
                ),
            },
          );
          await householdRegistry.claimAndRegisterDevice(
            houseId: houseUid,
            device: lookedUp,
            assignment: assignment,
            claimTokenHash: ClaimTokenHasher.hashToken(qr.claimToken),
          );

          // Persist locally in SQLite v4 and verify Sensor UIDs & Device Title round-trip.
          final claimedPhysical = PhysicalDevice.fromMap(
            lookedUp.deviceId,
            rtdb.deviceRegistry[lookedUp.deviceId]!,
          );
          await dao.upsertPhysicalDevice(claimedPhysical, syncedAt: 100);
          await dao.upsertHouseholdDevice(houseUid, assignment, syncedAt: 100);

          final cached = await dao.getPhysicalDevice(lookedUp.deviceId);
          expect(cached?.inventoryLabel, title);
          expect(cached?.gangCount, c.gangs);
          expect(cached?.capabilities.relayControl, expectedRelay);
          for (final spec in lookedUp.orderedGangSpecs) {
            expect(
              cached?.gangSpecs[spec.gangId]?.monitoringSerialNumber,
              spec.monitoringSerialNumber,
            );
          }
        }

        // Cross-device duplicate Sensor UID must be rejected.
        await expectLater(
          provisioning.provisionDevice(
            inventoryLabel: 'Duplicate Sensor Socket',
            deviceType: ScaleDeviceType.socket,
            serialNumber: 'SV-UNIQUE-SERIAL-999',
            gangCount: 1,
            gangSpecs: const <String, GangSpec>{
              'gang_1': GangSpec(
                gangId: 'gang_1',
                gangNumber: 1,
                hasRelay: false,
                hasMonitoring: true,
                monitoringSerialNumber: 'PZEM-M-001',
              ),
            },
            requireSensorUids: true,
          ),
          throwsA(
            isA<DeviceProvisioningException>().having(
              (e) => e.code,
              'code',
              DeviceProvisioningErrorCode.duplicateSensorUid,
            ),
          ),
        );

        // Failed Firebase write must not issue a QR code.
        rtdb.failAdminWrite = true;
        await expectLater(
          provisioning.provisionDevice(
            inventoryLabel: 'Failing Write Switch',
            deviceType: ScaleDeviceType.switchDevice,
            serialNumber: 'SV-FAIL-WRITE-1',
            gangCount: 1,
            gangSpecs: const <String, GangSpec>{
              'gang_1': GangSpec(
                gangId: 'gang_1',
                gangNumber: 1,
                hasRelay: true,
                hasMonitoring: true,
                monitoringSerialNumber: 'PZEM-FAIL-001',
              ),
            },
            requireSensorUids: true,
          ),
          throwsA(isA<DeviceProvisioningException>()),
        );
        rtdb.failAdminWrite = false;

        // Failed post-write Firebase verification must not issue a QR code.
        rtdb.verifyAfterWrite = false;
        await expectLater(
          provisioning.provisionDevice(
            inventoryLabel: 'Unverified Write Switch',
            deviceType: ScaleDeviceType.switchDevice,
            serialNumber: 'SV-FAIL-VERIFY-1',
            gangCount: 1,
            gangSpecs: const <String, GangSpec>{
              'gang_1': GangSpec(
                gangId: 'gang_1',
                gangNumber: 1,
                hasRelay: true,
                hasMonitoring: true,
                monitoringSerialNumber: 'PZEM-FAIL-002',
              ),
            },
            requireSensorUids: true,
          ),
          throwsA(isA<DeviceProvisioningException>()),
        );

        await localDb.close();
        if (tempDir.existsSync()) {
          await tempDir.delete(recursive: true);
        }
        householdRegistry.dispose();
        conn.dispose();
      },
    );

    testWidgets(
      'Socket suppresses relay controls in RelayRoutingAdapter, DeviceSetupScreen, and DeviceCard even on legacy hasRelay=true records; Switch enables both relay & monitoring',
      (WidgetTester tester) async {
        // Legacy/corrupt Socket record claiming hasRelay=true.
        const legacyCorruptSocket = PhysicalDevice(
          deviceId: 'SV-SKT1-LEGACY',
          serialNumber: 'SV-OUT-LEGACY',
          deviceType: ScaleDeviceType.socket,
          hardwareModel: 'Legacy Socket',
          hardwareVersion: '1.0',
          inventoryLabel: 'Fridge Monitoring Socket',
          gangCount: 1,
          claimStatus: DeviceClaimStatus.claimed,
          ownerHouseId: 'house_demo',
          capabilities: DeviceCapabilities(
            relayControl: true,
            electricityMonitoring: false,
          ),
          gangSpecs: <String, GangSpec>{
            'gang_1': GangSpec(
              gangId: 'gang_1',
              gangNumber: 1,
              hasRelay: true,
              hasMonitoring: true,
              sensorType: GangSensorType.pzem004t,
              monitoringSerialNumber: 'PZEM-SKT-77',
            ),
          },
        );
        const switchDevice = PhysicalDevice(
          deviceId: 'SV-SW1-ROOM',
          serialNumber: 'SV-SW-ROOM',
          deviceType: ScaleDeviceType.switchDevice,
          hardwareModel: 'ScaleVision 1G Switch',
          hardwareVersion: '1.0',
          inventoryLabel: 'Bedroom Light Switch',
          gangCount: 1,
          claimStatus: DeviceClaimStatus.claimed,
          ownerHouseId: 'house_demo',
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
              monitoringSerialNumber: 'PZEM-SW-88',
            ),
          },
        );

        // Capability resolver + RelayRoutingAdapter block Socket relay commands.
        expect(
          DeviceCapabilityResolver.supportsRelayControl(
            ScaleDeviceType.socket,
            gangHasRelay: true,
          ),
          isFalse,
        );
        expect(
          () => RelayRoutingAdapter.resolveAndValidateCommand(
            householdId: 'house_demo',
            view: RegisteredDeviceView(
              assignment: const HouseholdDevice(
                deviceId: 'SV-SKT1-LEGACY',
                customName: 'Fridge Socket',
                registeredAt: 100,
              ),
              physical: legacyCorruptSocket,
            ),
            gangId: 'gang_1',
            desiredState: true,
          ),
          throwsA(
            isA<RelayRoutingException>().having(
              (e) => e.code,
              'code',
              RelayRoutingErrorCode.relayUnsupported,
            ),
          ),
        );

        // Setup screen pre-fills Device Title & hides Relay Control on Socket.
        final auth = AuthService(firebaseEnabled: false);
        final registry = DeviceRegistryService(firebaseEnabled: false);
        final relay = RelayControlService(firebaseEnabled: false);
        final rooms = RoomService(firebaseEnabled: false);
        final provider = DeviceProvider(
          authService: auth,
          registryService: registry,
          relayService: relay,
          roomService: rooms,
        );
        provider.attach();
        await tester.pump(const Duration(milliseconds: 20));

        await tester.pumpWidget(
          ChangeNotifierProvider<DeviceProvider>.value(
            value: provider,
            child: const MaterialApp(
              home: DeviceSetupScreen(
                device: legacyCorruptSocket,
                claimTokenHash: 'abc',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Fridge Monitoring Socket'), findsOneWidget);
        expect(find.textContaining('PZEM-SKT-77'), findsOneWidget);
        expect(find.text('Energy Monitoring'), findsOneWidget);
        expect(find.text('Relay Control'), findsNothing);

        // DeviceCard hides Switch widget on Socket and renders Switch widget on Switch.
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ListView(
                children: [
                  DeviceCard(
                    view: const RegisteredDeviceView(
                      assignment: HouseholdDevice(
                        deviceId: 'SV-SKT1-LEGACY',
                        customName: 'Fridge Socket',
                        registeredAt: 100,
                        gangs: <String, GangConfig>{
                          'gang_1': GangConfig(
                            gangId: 'gang_1',
                            customName: 'Fridge Line',
                          ),
                        },
                      ),
                      physical: legacyCorruptSocket,
                      runtime: DeviceRuntime(
                        deviceId: 'SV-SKT1-LEGACY',
                        online: true,
                        gangs: <String, GangRuntime>{
                          'gang_1': GangRuntime(
                            gangId: 'gang_1',
                            telemetry: GangTelemetry(
                              powerWatts: 120.5,
                              energyKwh: 3.4,
                            ),
                          ),
                        },
                      ),
                    ),
                    provider: provider,
                    onToggleGang: (_, _) async {},
                    onRetryGang: (_) async {},
                    onEdit: () {},
                  ),
                  DeviceCard(
                    view: const RegisteredDeviceView(
                      assignment: HouseholdDevice(
                        deviceId: 'SV-SW1-ROOM',
                        customName: 'Bedroom Switch',
                        registeredAt: 100,
                        gangs: <String, GangConfig>{
                          'gang_1': GangConfig(
                            gangId: 'gang_1',
                            customName: 'Ceiling Light',
                          ),
                        },
                      ),
                      physical: switchDevice,
                    ),
                    provider: provider,
                    onToggleGang: (_, _) async {},
                    onRetryGang: (_) async {},
                    onEdit: () {},
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('gang_switch_SV-SKT1-LEGACY_gang_1')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('gang_switch_SV-SW1-ROOM_gang_1')),
          findsOneWidget,
        );
        expect(find.textContaining('Sensor UID: PZEM-SKT-77'), findsOneWidget);
        expect(find.textContaining('120.5 W'), findsOneWidget);
        expect(find.textContaining('Sensor UID: PZEM-SW-88'), findsOneWidget);
        expect(
          find.textContaining('Energy Monitoring: Enabled'),
          findsOneWidget,
        );

        provider.dispose();
        registry.dispose();
        relay.dispose();
        rooms.dispose();
      },
    );
  });
}
