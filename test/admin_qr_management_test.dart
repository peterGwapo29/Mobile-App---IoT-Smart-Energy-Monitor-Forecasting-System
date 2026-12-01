import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myapp/models/device_capabilities_model.dart';
import 'package:myapp/models/gang_model.dart';
import 'package:myapp/models/physical_device_model.dart';
import 'package:myapp/models/qr_payload_model.dart';
import 'package:myapp/providers/admin_provisioning_provider.dart';
import 'package:myapp/providers/device_provider.dart';
import 'package:myapp/screens/admin/admin_create_device_screen.dart';
import 'package:myapp/screens/admin/admin_edit_device_screen.dart';
import 'package:myapp/screens/admin/admin_inventory_screen.dart';
import 'package:myapp/screens/admin/admin_login_screen.dart';
import 'package:myapp/screens/admin/admin_qr_label_screen.dart';
import 'package:myapp/screens/login_screen.dart';
import 'package:myapp/services/admin_auth_service.dart';
import 'package:myapp/services/auth_service.dart';
import 'package:myapp/services/claim_token_hasher.dart';
import 'package:myapp/services/connectivity_service.dart';
import 'package:myapp/services/device_provisioning_service.dart';
import 'package:myapp/services/device_registry_service.dart';
import 'package:myapp/services/firebase_service.dart';
import 'package:myapp/services/qr_label_exporter.dart';
import 'package:myapp/services/relay_control_service.dart';
import 'package:myapp/services/room_service.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  Future<
    ({
      AdminAuthService adminAuth,
      DeviceRegistryService registry,
      ConnectivityService connectivity,
      DeviceProvisioningService provisioning,
      AdminProvisioningProvider adminProvider,
      AuthService auth,
      RelayControlService relay,
      RoomService rooms,
      DeviceProvider deviceProvider,
      FirebaseService firebaseService,
    })
  >
  buildHarness({
    bool firebaseEnabled = false,
    bool? allowDebugMockOverride,
  }) async {
    final adminAuth = AdminAuthService(
      firebaseEnabled: firebaseEnabled,
      allowDebugMockOverride: allowDebugMockOverride,
    );
    final registry = DeviceRegistryService(firebaseEnabled: false);
    final conn = ConnectivityService(
      checkConnectivityOverride: () async => <ConnectivityResult>[
        ConnectivityResult.wifi,
      ],
      onConnectivityChangedOverride:
          const Stream<List<ConnectivityResult>>.empty(),
    );
    await conn.start();
    final provisioning = DeviceProvisioningService(
      adminAuth: adminAuth,
      registryService: registry,
      connectivity: conn,
      firebaseEnabled: firebaseEnabled,
    );
    final exporter = QrLabelExporter();
    final adminProvider = AdminProvisioningProvider(
      adminAuthService: adminAuth,
      provisioningService: provisioning,
      labelExporter: exporter,
    );
    final auth = AuthService(firebaseEnabled: false);
    final relay = RelayControlService(firebaseEnabled: false);
    final rooms = RoomService(firebaseEnabled: false);
    final deviceProvider = DeviceProvider(
      authService: auth,
      registryService: registry,
      relayService: relay,
      roomService: rooms,
    );
    final firebaseService = FirebaseService(firebaseEnabled: false);

    return (
      adminAuth: adminAuth,
      registry: registry,
      connectivity: conn,
      provisioning: provisioning,
      adminProvider: adminProvider,
      auth: auth,
      relay: relay,
      rooms: rooms,
      deviceProvider: deviceProvider,
      firebaseService: firebaseService,
    );
  }

  group('Admin Login Security & Isolation', () {
    testWidgets(
      'accepts valid debug credentials, rejects invalid ones, supports logout, and hides/blocks mock login in release simulation',
      (WidgetTester tester) async {
        // 1) Debug mode allowed -> LoginScreen shows Admin Login
        final debugHarness = await buildHarness(
          firebaseEnabled: true,
          allowDebugMockOverride: true,
        );

        await tester.pumpWidget(
          MultiProvider(
            providers: [
              Provider<AuthService>.value(value: debugHarness.auth),
              Provider<FirebaseService>.value(
                value: debugHarness.firebaseService,
              ),
              ChangeNotifierProvider<AdminProvisioningProvider>.value(
                value: debugHarness.adminProvider,
              ),
            ],
            child: const MaterialApp(home: LoginScreen()),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Admin Login'), findsOneWidget);

        await tester.tap(find.text('Admin Login'));
        await tester.pumpAndSettle();
        expect(find.byType(AdminLoginScreen), findsOneWidget);

        final localDebugBtn = find.text('Use Local Debug Admin (Offline Only)');
        expect(localDebugBtn, findsOneWidget);

        // Wrong credentials rejected in local debug mode
        await tester.enterText(
          find.widgetWithText(TextFormField, 'Admin Email'),
          'wrong@example.com',
        );
        await tester.enterText(
          find.widgetWithText(TextFormField, 'Password'),
          'badpass',
        );
        await tester.ensureVisible(localDebugBtn);
        await tester.tap(localDebugBtn);
        await tester.pumpAndSettle();
        expect(find.text('Invalid testing admin credentials.'), findsOneWidget);
        expect(debugHarness.adminProvider.isAdmin, isFalse);

        // Valid testing credentials succeed in local debug mode
        await tester.enterText(
          find.widgetWithText(TextFormField, 'Admin Email'),
          'peterolanolan@gmail.com',
        );
        await tester.enterText(
          find.widgetWithText(TextFormField, 'Password'),
          'password',
        );
        await tester.ensureVisible(localDebugBtn);
        await tester.tap(localDebugBtn);
        await tester.pumpAndSettle();

        expect(find.byType(AdminInventoryScreen), findsOneWidget);
        expect(
          find.text(
            'Local Debug Mode (Offline Only) — Not saved to Firebase RTDB; cannot be scanned by live household accounts.',
          ),
          findsOneWidget,
        );
        expect(debugHarness.adminProvider.isAdmin, isTrue);
        expect(debugHarness.adminProvider.isDebugMockSession, isTrue);

        // Logout clears session & navigates back to LoginScreen
        await tester.tap(find.byTooltip('Logout admin'));
        await tester.pumpAndSettle();
        expect(find.byType(LoginScreen), findsOneWidget);
        expect(debugHarness.adminProvider.isAdmin, isFalse);
        expect(debugHarness.adminProvider.isDebugMockSession, isFalse);

        // 2) Release simulation (allowDebugMockOverride: false)
        final releaseHarness = await buildHarness(
          firebaseEnabled: true,
          allowDebugMockOverride: false,
        );
        expect(
          releaseHarness.adminAuth.signInDebugAdmin(
            email: 'peterolanolan@gmail.com',
            password: 'password',
          ),
          isFalse,
        );
        expect(await releaseHarness.adminAuth.isAuthorizedAdmin(), isFalse);

        await tester.pumpWidget(
          MultiProvider(
            providers: [
              Provider<AuthService>.value(value: releaseHarness.auth),
              Provider<FirebaseService>.value(
                value: releaseHarness.firebaseService,
              ),
              ChangeNotifierProvider<AdminProvisioningProvider>.value(
                value: releaseHarness.adminProvider,
              ),
            ],
            child: const MaterialApp(home: LoginScreen()),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Admin Login'), findsOneWidget);
        await tester.tap(find.text('Admin Login'));
        await tester.pumpAndSettle();
        expect(find.byType(AdminLoginScreen), findsOneWidget);
        expect(find.text('Use Local Debug Admin (Offline Only)'), findsNothing);

        // Household user blocked from AdminEditDeviceScreen
        await tester.pumpWidget(
          ChangeNotifierProvider<AdminProvisioningProvider>.value(
            value: releaseHarness.adminProvider,
            child: const MaterialApp(
              home: AdminEditDeviceScreen(deviceId: 'SV-SW2-DEMO01'),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Administrator Access Required'), findsOneWidget);

        debugHarness.adminProvider.dispose();
        debugHarness.deviceProvider.dispose();
        debugHarness.connectivity.dispose();
        debugHarness.registry.dispose();
        debugHarness.relay.dispose();
        debugHarness.rooms.dispose();
        releaseHarness.adminProvider.dispose();
        releaseHarness.deviceProvider.dispose();
        releaseHarness.connectivity.dispose();
        releaseHarness.registry.dispose();
        releaseHarness.relay.dispose();
        releaseHarness.rooms.dispose();
      },
    );
  });

  group('Admin Create, QR Compatibility, Edit & Delete Flows', () {
    test(
      'creates 1G, 2G PZEM, and 3G devices with unique IDs, validates serials, preserves QR compatibility across edits, and enforces safe delete',
      () async {
        final h = await buildHarness(
          firebaseEnabled: true,
          allowDebugMockOverride: true,
        );
        expect(
          await h.adminProvider.loginDebugAdmin(
            email: 'peterolanolan@gmail.com',
            password: 'password',
          ),
          isTrue,
        );

        // Create 1-gang outlet
        final res1g = await h.adminProvider.provisionDevice(
          inventoryLabel: '1G Switch',
          deviceType: ScaleDeviceType.switchDevice,
          hardwareModel: 'SV-1G',
          serialNumber: 'SV-OUT-000001',
          gangCount: 1,
          capabilities: const DeviceCapabilities(relayControl: true),
          gangSpecs: const <String, GangSpec>{
            'gang_1': GangSpec(
              gangId: 'gang_1',
              gangNumber: 1,
              gangName: 'CR Light',
              hasRelay: true,
              hasMonitoring: false,
            ),
          },
        );
        expect(res1g.device.gangCount, 1);
        expect(res1g.device.gangSpecs['gang_1']?.gangName, 'CR Light');

        // Create 2-gang PZEM outlet with monitoring module details
        final res2g = await h.adminProvider.provisionDevice(
          inventoryLabel: '2G PZEM Socket',
          deviceType: ScaleDeviceType.socket,
          hardwareModel: 'SV-OUTLET-2G',
          serialNumber: 'SV-OUT-000002',
          gangCount: 2,
          capabilities: const DeviceCapabilities(
            relayControl: true,
            electricityMonitoring: true,
            voltageMonitoring: true,
            currentMonitoring: true,
            activePowerMonitoring: true,
            energyMonitoring: true,
          ),
          gangSpecs: const <String, GangSpec>{
            'gang_1': GangSpec(
              gangId: 'gang_1',
              gangNumber: 1,
              gangName: 'Gang 1',
              hasRelay: true,
              hasMonitoring: true,
              sensorType: GangSensorType.pzem004t,
              sensorChannel: 'pzem_1',
              monitoringModel: 'PZEM-004T',
              monitoringSerialNumber: 'PZ-001',
              communicationProtocol: 'UART',
              ctRatedCurrent: 100.0,
            ),
            'gang_2': GangSpec(
              gangId: 'gang_2',
              gangNumber: 2,
              gangName: 'Gang 2',
              hasRelay: true,
              hasMonitoring: true,
              sensorType: GangSensorType.pzem004t,
              sensorChannel: 'pzem_2',
              monitoringModel: 'PZEM-004T',
              monitoringSerialNumber: 'PZ-002',
              communicationProtocol: 'UART',
              ctRatedCurrent: 100.0,
            ),
          },
        );
        expect(res2g.device.deviceId, isNot(res1g.device.deviceId));
        final roundTrip2g = PhysicalDevice.fromMap(
          res2g.device.deviceId,
          res2g.device.toMap(),
        );
        expect(roundTrip2g.gangSpecs['gang_1']?.monitoringModel, 'PZEM-004T');
        expect(roundTrip2g.gangSpecs['gang_1']?.ctRatedCurrent, 100.0);

        // Create 3-gang switch
        final res3g = await h.adminProvider.provisionDevice(
          inventoryLabel: '3G Switch',
          deviceType: ScaleDeviceType.switchDevice,
          hardwareModel: 'SV-3G',
          serialNumber: 'SV-OUT-000003',
          gangCount: 3,
          capabilities: const DeviceCapabilities(relayControl: true),
          gangSpecs: const <String, GangSpec>{
            'gang_1': GangSpec(
              gangId: 'gang_1',
              gangNumber: 1,
              gangName: 'G1',
              hasRelay: true,
              hasMonitoring: false,
            ),
            'gang_2': GangSpec(
              gangId: 'gang_2',
              gangNumber: 2,
              gangName: 'G2',
              hasRelay: true,
              hasMonitoring: false,
            ),
            'gang_3': GangSpec(
              gangId: 'gang_3',
              gangNumber: 3,
              gangName: 'G3',
              hasRelay: true,
              hasMonitoring: false,
            ),
          },
        );
        expect(res3g.device.gangCount, 3);

        // Duplicate serial rejected
        await expectLater(
          h.adminProvider.provisionDevice(
            inventoryLabel: 'Dup Serial',
            deviceType: ScaleDeviceType.switchDevice,
            hardwareModel: 'SV-1G',
            serialNumber: 'sv-out-000002',
            gangCount: 1,
            capabilities: const DeviceCapabilities(relayControl: true),
            gangSpecs: const <String, GangSpec>{
              'gang_1': GangSpec(
                gangId: 'gang_1',
                gangNumber: 1,
                hasRelay: true,
                hasMonitoring: false,
              ),
            },
          ),
          throwsA(
            isA<DeviceProvisioningException>().having(
              (e) => e.code,
              'code',
              DeviceProvisioningErrorCode.duplicateSerialNumber,
            ),
          ),
        );

        // Verify QR payload & Phase 3 compatibility even AFTER editing metadata on res2g!
        final parsed2g = QrPayload.parse(res2g.claimQrUri);
        expect(parsed2g.deviceId, res2g.device.deviceId);
        expect(parsed2g.claimToken.length, 64);

        final edited2g = await h.adminProvider.editDevice(
          existing: res2g.device,
          inventoryLabel: '2G PZEM Socket Revised',
          deviceType: ScaleDeviceType.socket,
          hardwareModel: 'SV-OUTLET-2G-REV2',
          serialNumber: 'SV-OUT-000002-R',
          gangCount: 2,
          firmwareVersion: '2.1.0',
          capabilities: res2g.device.capabilities,
          gangSpecs: <String, GangSpec>{
            'gang_1': res2g.device.gangSpecs['gang_1']!.copyWith(
              gangName: 'Fridge Outlet',
            ),
            'gang_2': res2g.device.gangSpecs['gang_2']!.copyWith(
              gangName: 'Microwave Outlet',
            ),
          },
        );
        expect(edited2g.deviceId, res2g.device.deviceId);
        expect(edited2g.claimStatus, DeviceClaimStatus.unclaimed);
        expect(edited2g.serialNumber, 'SV-OUT-000002-R');
        expect(edited2g.gangSpecs['gang_1']?.gangName, 'Fridge Outlet');

        // Old serial is released, duplicate against another active serial is rejected.
        await expectLater(
          h.adminProvider.editDevice(
            existing: edited2g,
            inventoryLabel: 'Conflict Serial',
            deviceType: ScaleDeviceType.socket,
            hardwareModel: 'SV-OUTLET-2G-REV2',
            serialNumber: 'SV-OUT-000003',
            gangCount: 2,
            capabilities: edited2g.capabilities,
            gangSpecs: edited2g.gangSpecs,
          ),
          throwsA(
            isA<DeviceProvisioningException>().having(
              (e) => e.code,
              'code',
              DeviceProvisioningErrorCode.duplicateSerialNumber,
            ),
          ),
        );

        // Phase 3 lookup & claim on edited2g succeeds using the ORIGINAL QR code!
        final lookup2g = await h.deviceProvider.lookupDeviceForQr(
          res2g.claimQrUri,
        );
        expect(lookup2g.physicalDevice.hardwareModel, 'SV-OUTLET-2G-REV2');
        await h.deviceProvider.registerDevice(
          device: lookup2g.physicalDevice,
          customName: 'Kitchen Outlet',
          gangs: const <String, GangConfig>{
            'gang_1': GangConfig(gangId: 'gang_1', customName: 'Fridge'),
            'gang_2': GangConfig(gangId: 'gang_2', customName: 'Microwave'),
          },
          claimTokenHash: lookup2g.claimTokenHash,
        );

        // Sync claimed copy back into inventory & verify protected structural edits & deletion are blocked.
        await h.adminProvider.loadInventory();
        final claimed2g = h.adminProvider.findById(res2g.device.deviceId)!;
        expect(claimed2g.claimStatus, DeviceClaimStatus.claimed);
        expect(claimed2g.ownerHouseId, 'house_demo');

        await expectLater(
          h.adminProvider.editDevice(
            existing: claimed2g,
            inventoryLabel: 'Try Change Gangs',
            deviceType: ScaleDeviceType.socket,
            hardwareModel: 'SV-OUTLET-2G-REV2',
            serialNumber: claimed2g.serialNumber,
            gangCount: 3, // forbidden structural edit on claimed device
            capabilities: claimed2g.capabilities,
            gangSpecs: <String, GangSpec>{
              ...claimed2g.gangSpecs,
              'gang_3': const GangSpec(
                gangId: 'gang_3',
                gangNumber: 3,
                hasRelay: true,
                hasMonitoring: false,
              ),
            },
          ),
          throwsA(
            isA<DeviceProvisioningException>().having(
              (e) => e.code,
              'code',
              DeviceProvisioningErrorCode.invalidStateTransition,
            ),
          ),
        );

        await expectLater(
          h.adminProvider.deleteDevice(claimed2g),
          throwsA(
            isA<DeviceProvisioningException>().having(
              (e) => e.code,
              'code',
              DeviceProvisioningErrorCode.invalidStateTransition,
            ),
          ),
        );

        // Delete unclaimed 1G device: credential revoked, serial released, no orphaned record
        await h.adminProvider.deleteDevice(res1g.device);
        expect(h.adminProvider.findById(res1g.device.deviceId), isNull);
        expect(h.registry.hasDemoDevice(res1g.device.deviceId), isFalse);
        expect(h.registry.hasDemoSerial('SV-OUT-000001'), isFalse);
        expect(h.registry.isDemoTokenRevoked(res1g.device.deviceId), isTrue);

        // Subsequent Phase 3 scan on deleted device fails
        await expectLater(
          h.deviceProvider.lookupDeviceForQr(res1g.claimQrUri),
          throwsA(
            isA<DeviceRegistrationException>().having(
              (e) => e.code,
              'code',
              DeviceRegistrationErrorCode.notFound,
            ),
          ),
        );
        // Hash token never exposed in PhysicalDevice
        expect(
          res1g.device.toMap().toString(),
          isNot(contains(QrPayload.parse(res1g.claimQrUri).claimToken)),
        );
        expect(
          ClaimTokenHasher.hashToken(
            QrPayload.parse(res2g.claimQrUri).claimToken,
          ),
          isNot(QrPayload.parse(res2g.claimQrUri).claimToken),
        );

        h.adminProvider.dispose();
        h.deviceProvider.dispose();
        h.connectivity.dispose();
        h.registry.dispose();
        h.relay.dispose();
        h.rooms.dispose();
      },
    );

    testWidgets(
      'mobile Admin UI: Create -> View QR -> Edit -> Delete unclaimed device with confirmation dialog',
      (WidgetTester tester) async {
        final h = await buildHarness(
          firebaseEnabled: true,
          allowDebugMockOverride: true,
        );
        await h.adminProvider.loginDebugAdmin(
          email: 'peterolanolan@gmail.com',
          password: 'password',
        );

        await tester.pumpWidget(
          ChangeNotifierProvider<AdminProvisioningProvider>.value(
            value: h.adminProvider,
            child: const MaterialApp(home: AdminInventoryScreen()),
          ),
        );
        await tester.pumpAndSettle();

        // Open Create Device screen
        await tester.tap(find.text('Provision Device'));
        await tester.pumpAndSettle();
        expect(find.byType(AdminCreateDeviceScreen), findsOneWidget);

        await tester.enterText(
          find.byKey(const ValueKey('provision_device_title')),
          'Kitchen Socket Pro',
        );
        await tester.tap(find.byKey(const ValueKey('provision_device_type')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Socket').last);
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const ValueKey('provision_serial_number')),
          'SV-UI-000099',
        );
        await tester.tap(find.byKey(const ValueKey('provision_gang_count')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('2 Gangs').last);
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const ValueKey('gang_sensor_uid_1')),
          'PZEM-UI-101',
        );
        await tester.enterText(
          find.byKey(const ValueKey('gang_sensor_uid_2')),
          'PZEM-UI-102',
        );
        final createBtn = find.byKey(const ValueKey('provision_submit_button'));
        await tester.scrollUntilVisible(
          createBtn,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(createBtn);
        await tester.pumpAndSettle();

        expect(find.byType(AdminQrLabelScreen), findsOneWidget);
        expect(find.text('Serial: SV-UI-000099'), findsOneWidget);
        expect(find.text('Export / Print QR Label'), findsOneWidget);

        // Return to Inventory
        final backBtn1 = find.text('Back to Inventory');
        await tester.scrollUntilVisible(
          backBtn1,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(backBtn1);
        await tester.pumpAndSettle();
        expect(find.byType(AdminInventoryScreen), findsOneWidget);

        final createdDevice = h.adminProvider.devices.firstWhere(
          (d) => d.serialNumber == 'SV-UI-000099',
        );
        expect(createdDevice.capabilities.relayControl, isFalse);
        expect(createdDevice.capabilities.electricityMonitoring, isTrue);
        final cardFinder = find.byKey(
          ValueKey('admin_device_card_${createdDevice.deviceId}'),
        );
        await tester.scrollUntilVisible(
          cardFinder,
          200,
          scrollable: find.byType(Scrollable).first,
        );

        // View QR from list retains live QR label for this session
        await tester.tap(
          find.descendant(of: cardFinder, matching: find.text('View QR')),
        );
        await tester.pumpAndSettle();
        expect(find.byType(AdminQrLabelScreen), findsOneWidget);
        expect(find.text('Export / Print QR Label'), findsOneWidget);

        final backBtn2 = find.text('Back to Inventory');
        await tester.scrollUntilVisible(
          backBtn2,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(backBtn2);
        await tester.pumpAndSettle();

        // Open Edit screen
        await tester.tap(
          find.descendant(of: cardFinder, matching: find.text('Edit')),
        );
        await tester.pumpAndSettle();
        expect(find.byType(AdminEditDeviceScreen), findsOneWidget);

        await tester.enterText(
          find.byKey(const ValueKey('edit_device_title')),
          'ScaleVision-2G-Pro',
        );
        await tester.enterText(
          find.byKey(const ValueKey('edit_gang_sensor_uid_2')),
          'PZEM-UI-202',
        );
        final saveBtn = find.byKey(const ValueKey('edit_save_button'));
        await tester.scrollUntilVisible(
          saveBtn,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(saveBtn);
        await tester.pumpAndSettle();

        expect(find.byType(AdminInventoryScreen), findsOneWidget);
        final edited = h.adminProvider.findById(createdDevice.deviceId)!;
        expect(edited.inventoryLabel, 'ScaleVision-2G-Pro');
        expect(
          edited.gangSpecs['gang_2']?.monitoringSerialNumber,
          'PZEM-UI-202',
        );

        // Dismiss Snackbar before tapping delete button cleanly
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();

        // Delete unclaimed device via confirmation dialog
        await tester.scrollUntilVisible(
          cardFinder,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(
          find.descendant(
            of: cardFinder,
            matching: find.byIcon(Icons.delete_outline),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Delete Unclaimed Device'), findsOneWidget);
        await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
        await tester.pumpAndSettle();

        expect(h.adminProvider.findById(createdDevice.deviceId), isNull);

        h.adminProvider.dispose();
        h.deviceProvider.dispose();
        h.connectivity.dispose();
        h.registry.dispose();
        h.relay.dispose();
        h.rooms.dispose();
      },
    );
  });
}
