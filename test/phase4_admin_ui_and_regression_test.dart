import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myapp/models/device_capabilities_model.dart';
import 'package:myapp/models/gang_model.dart';
import 'package:myapp/models/physical_device_model.dart';
import 'package:myapp/providers/admin_provisioning_provider.dart';
import 'package:myapp/providers/household_provider.dart';
import 'package:myapp/screens/admin/admin_create_device_screen.dart';
import 'package:myapp/screens/admin/admin_device_detail_screen.dart';
import 'package:myapp/screens/admin/admin_guard.dart';
import 'package:myapp/screens/admin/admin_inventory_screen.dart';
import 'package:myapp/screens/admin/admin_qr_label_screen.dart';
import 'package:myapp/screens/tabs/profile_screen.dart';
import 'package:myapp/services/admin_auth_service.dart';
import 'package:myapp/services/auth_service.dart';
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
      AdminProvisioningProvider adminProvider,
      DeviceRegistryService registry,
      ConnectivityService connectivity,
    })
  >
  createAdminHarness({required bool isAdmin}) async {
    final adminAuth = AdminAuthService(
      firebaseEnabled: false,
      demoIsAdmin: isAdmin,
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
    final provisioningService = DeviceProvisioningService(
      adminAuth: adminAuth,
      registryService: registry,
      connectivity: conn,
      firebaseEnabled: false,
    );
    final exporter = QrLabelExporter();
    final adminProvider = AdminProvisioningProvider(
      adminAuthService: adminAuth,
      provisioningService: provisioningService,
      labelExporter: exporter,
    );
    await adminProvider.refreshAdminStatus();
    return (
      adminProvider: adminProvider,
      registry: registry,
      connectivity: conn,
    );
  }

  group('Phase 4 Admin UI, Guard & Regression Tests', () {
    testWidgets(
      'AdminGuard blocks non-admin access and ProfileScreen hides Admin entry from ordinary household users',
      (WidgetTester tester) async {
        final harness = await createAdminHarness(isAdmin: false);
        final auth = AuthService(firebaseEnabled: false);
        final firebaseService = FirebaseService(firebaseEnabled: false);
        final householdProvider = HouseholdProvider(
          authService: auth,
          firebaseService: firebaseService,
        );

        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider<AdminProvisioningProvider>.value(
                value: harness.adminProvider,
              ),
              ChangeNotifierProvider<HouseholdProvider>.value(
                value: householdProvider,
              ),
              Provider<AuthService>.value(value: auth),
            ],
            child: const MaterialApp(home: ProfileScreen()),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Device Provisioning (Admin)'), findsNothing);

        await tester.pumpWidget(
          ChangeNotifierProvider<AdminProvisioningProvider>.value(
            value: harness.adminProvider,
            child: const MaterialApp(
              home: AdminGuard(child: Text('Secret Admin Body')),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Administrator Access Required'), findsOneWidget);
        expect(find.text('Secret Admin Body'), findsNothing);

        householdProvider.dispose();
        harness.adminProvider.dispose();
        harness.connectivity.dispose();
        harness.registry.dispose();
      },
    );

    testWidgets(
      'ProfileScreen reveals Admin entry for authorized admin and AdminInventoryScreen searches/filters inventory',
      (WidgetTester tester) async {
        final harness = await createAdminHarness(isAdmin: true);
        final auth = AuthService(firebaseEnabled: false);
        final firebaseService = FirebaseService(firebaseEnabled: false);
        final householdProvider = HouseholdProvider(
          authService: auth,
          firebaseService: firebaseService,
        );

        await harness.adminProvider.provisionDevice(
          customDeviceId: 'SV-SW2-INV01',
          inventoryLabel: 'Lobby Switch',
          deviceType: ScaleDeviceType.switchDevice,
          hardwareModel: 'ScaleVision-2G',
          serialNumber: 'SN-INV-01',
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
        await harness.adminProvider.provisionDevice(
          customDeviceId: 'SV-SKT2-INV02',
          inventoryLabel: 'Kitchen Socket',
          deviceType: ScaleDeviceType.socket,
          hardwareModel: 'ScaleVision-PZEM',
          serialNumber: 'SN-INV-02',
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

        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider<AdminProvisioningProvider>.value(
                value: harness.adminProvider,
              ),
              ChangeNotifierProvider<HouseholdProvider>.value(
                value: householdProvider,
              ),
              Provider<AuthService>.value(value: auth),
            ],
            child: const MaterialApp(home: ProfileScreen()),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Device Provisioning (Admin)'), findsOneWidget);
        await tester.tap(find.text('Device Provisioning (Admin)'));
        await tester.pumpAndSettle();

        expect(find.byType(AdminInventoryScreen), findsOneWidget);
        expect(find.text('SV-SW2-INV01'), findsOneWidget);
        expect(find.text('SV-SKT2-INV02'), findsOneWidget);

        // Search filter
        await tester.enterText(find.byType(TextField), 'SV-SKT2-INV02');
        await tester.pumpAndSettle();
        expect(find.textContaining('SN-INV-02'), findsOneWidget);
        expect(find.text('SV-SW2-INV01'), findsNothing);

        householdProvider.dispose();
        harness.adminProvider.dispose();
        harness.connectivity.dispose();
        harness.registry.dispose();
      },
    );

    testWidgets(
      'AdminCreateDeviceScreen validates, provisions via simplified form, and displays AdminQrLabelScreen without plaintext token text',
      (WidgetTester tester) async {
        final harness = await createAdminHarness(isAdmin: true);

        await tester.pumpWidget(
          ChangeNotifierProvider<AdminProvisioningProvider>.value(
            value: harness.adminProvider,
            child: const MaterialApp(home: AdminCreateDeviceScreen()),
          ),
        );
        await tester.pumpAndSettle();

        // Submitting empty form triggers validation errors.
        final submitButton = find.byKey(
          const ValueKey('provision_submit_button'),
        );
        await tester.scrollUntilVisible(
          submitButton,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(submitButton);
        await tester.pumpAndSettle();
        expect(
          find.text('Serial number / Device UID is required.'),
          findsOneWidget,
        );

        // Fill simplified form fields and submit.
        await tester.enterText(
          find.byKey(const ValueKey('provision_device_title')),
          'Kitchen Socket UI',
        );
        await tester.tap(find.byKey(const ValueKey('provision_device_type')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Socket').last);
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const ValueKey('provision_serial_number')),
          'SN-UI-TEST-01',
        );
        await tester.enterText(
          find.byKey(const ValueKey('gang_sensor_uid_1')),
          'PZEM-UI-001',
        );
        await tester.pumpAndSettle();

        await tester.scrollUntilVisible(
          submitButton,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(submitButton);
        await tester.pumpAndSettle();

        expect(find.byType(AdminQrLabelScreen), findsOneWidget);
        expect(find.text('Export / Print QR Label'), findsOneWidget);
        expect(find.text('Serial: SN-UI-TEST-01'), findsOneWidget);

        // Plaintext URI / token parameter must NOT be rendered in any Text widget.
        final textWidgets = tester.widgetList<Text>(find.byType(Text));
        for (final tw in textWidgets) {
          expect(tw.data ?? '', isNot(contains('scalevision://claim')));
          expect(tw.data ?? '', isNot(contains('&t=')));
        }

        harness.adminProvider.dispose();
        harness.connectivity.dispose();
        harness.registry.dispose();
      },
    );

    testWidgets(
      'AdminDeviceDetailScreen disables and revokes a device via confirmation dialogs',
      (WidgetTester tester) async {
        final harness = await createAdminHarness(isAdmin: true);
        final provisioned = await harness.adminProvider.provisionDevice(
          customDeviceId: 'SV-SW2-DETAIL1',
          inventoryLabel: 'Office Switch',
          deviceType: ScaleDeviceType.switchDevice,
          hardwareModel: 'ScaleVision-2G',
          serialNumber: 'SN-DETAIL-1',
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

        await tester.pumpWidget(
          ChangeNotifierProvider<AdminProvisioningProvider>.value(
            value: harness.adminProvider,
            child: MaterialApp(
              home: AdminDeviceDetailScreen(
                deviceId: provisioned.device.deviceId,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('SV-SW2-DETAIL1'), findsWidgets);

        final disableBtn = find.text('Disable Device');
        await tester.scrollUntilVisible(
          disableBtn,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(disableBtn);
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(FilledButton, 'Disable'));
        await tester.pumpAndSettle();

        expect(
          harness.adminProvider.findById('SV-SW2-DETAIL1')?.claimStatus,
          DeviceClaimStatus.disabled,
        );
        expect(find.text('Re-enable (Unclaimed)'), findsOneWidget);

        // Let the status SnackBar dismiss so it does not cover bottom buttons.
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();

        final revokeBtn = find.text('Revoke Device & Credential');
        await tester.scrollUntilVisible(
          revokeBtn,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.ensureVisible(revokeBtn);
        await tester.pumpAndSettle();
        await tester.tap(revokeBtn);
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(FilledButton, 'Revoke'));
        await tester.pumpAndSettle();

        expect(
          harness.adminProvider.findById('SV-SW2-DETAIL1')?.claimStatus,
          DeviceClaimStatus.revoked,
        );

        harness.adminProvider.dispose();
        harness.connectivity.dispose();
        harness.registry.dispose();
      },
    );

    test(
      'Regression check: AuthService, RoomService, and Switch 1/2 legacy relay paths remain intact',
      () async {
        final auth = AuthService(firebaseEnabled: false);
        expect(auth.houseId, 'house_demo');

        final rooms = RoomService(firebaseEnabled: false);
        final list = await rooms.watchRooms('house_demo').first;
        expect(list.length, greaterThanOrEqualTo(2));

        expect(
          RelayControlService.resolveRelayCommandPath(
            deviceId: 'legacy',
            gangId: 'gang_1',
            legacyRelayPath: 'switches/switch_gang_1/relayCmd',
          ),
          'switches/switch_gang_1/relayCmd',
        );
        expect(
          RelayControlService.resolveRelayCommandPath(
            deviceId: 'legacy',
            gangId: 'gang_2',
            legacyRelayPath: 'switches/switch_gang_2/relayCmd',
          ),
          'switches/switch_gang_2/relayCmd',
        );

        rooms.dispose();
      },
    );
  });
}
