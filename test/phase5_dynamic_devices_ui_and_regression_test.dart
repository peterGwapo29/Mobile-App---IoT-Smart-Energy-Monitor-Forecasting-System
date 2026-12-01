import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myapp/data/local_database.dart';
import 'package:myapp/data/local_device_dao.dart';
import 'package:myapp/models/device_capabilities_model.dart';
import 'package:myapp/models/gang_model.dart';
import 'package:myapp/models/physical_device_model.dart';
import 'package:myapp/providers/admin_provisioning_provider.dart';
import 'package:myapp/providers/device_provider.dart';
import 'package:myapp/providers/household_provider.dart';
import 'package:myapp/providers/sync_status_provider.dart';
import 'package:myapp/screens/main_nav_screen.dart';
import 'package:myapp/screens/tabs/dashboard_screen.dart';
import 'package:myapp/screens/tabs/devices_screen.dart';
import 'package:myapp/services/admin_auth_service.dart';
import 'package:myapp/services/auth_service.dart';
import 'package:myapp/services/connectivity_service.dart';
import 'package:myapp/services/device_provisioning_service.dart';
import 'package:myapp/services/device_registry_service.dart';
import 'package:myapp/services/firebase_service.dart';
import 'package:myapp/services/qr_label_exporter.dart';
import 'package:myapp/services/relay_control_service.dart';
import 'package:myapp/services/room_service.dart';
import 'package:myapp/services/sync_manager.dart';
import 'package:myapp/widgets/edit_device_sheet.dart';
import 'package:myapp/widgets/legacy_switches_card.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues(<String, Object>{});
    sqfliteFfiInit();
  });

  group('Phase 5 Dynamic Multi-Gang UI, Room Organization & Regression', () {
    testWidgets(
      'displays empty state + LegacySwitchesCard when 0 devices exist and preserves Switch 1/2 legacy paths',
      (WidgetTester tester) async {
        final written = <String, bool>{};
        final auth = AuthService(firebaseEnabled: false);
        final registry = DeviceRegistryService(firebaseEnabled: false);
        final relay = RelayControlService(
          firebaseEnabled: false,
          setRelayOverride: (path, val) async {
            written[path] = val;
          },
        );
        final roomSvc = RoomService(firebaseEnabled: false);
        final provider = DeviceProvider(
          authService: auth,
          registryService: registry,
          relayService: relay,
          roomService: roomSvc,
        );
        provider.attach();
        await tester.pump();
        // Unregister pre-seeded demo device to test true zero-device state.
        await provider.unregisterDevice('SV-SW2-DEMO01');
        await tester.pump();

        await tester.pumpWidget(
          ChangeNotifierProvider<DeviceProvider>.value(
            value: provider,
            child: const MaterialApp(home: DevicesScreen()),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('No Registered Devices Yet'), findsOneWidget);
        expect(find.byType(LegacySwitchesCard), findsOneWidget);
        expect(find.text('Switch 1'), findsOneWidget);
        expect(find.text('Switch 2'), findsOneWidget);

        // Toggle legacy Switch 1 and verify exact path write.
        final s1Switch = find.byKey(const ValueKey('legacy_switch_gang_1'));
        await tester.scrollUntilVisible(
          s1Switch,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(s1Switch);
        await tester.pumpAndSettle();
        expect(written['switches/switch_gang_1/relayCmd'], isTrue);

        provider.dispose();
        registry.dispose();
        relay.dispose();
        roomSvc.dispose();
      },
    );

    testWidgets(
      'dynamically renders 1G, 2G, and 3G devices grouped by room, filters empty/unassigned rooms, and handles invalid metadata safely',
      (WidgetTester tester) async {
        final auth = AuthService(firebaseEnabled: false);
        final registry = DeviceRegistryService(firebaseEnabled: false);
        final relay = RelayControlService(firebaseEnabled: false);
        final roomSvc = RoomService(firebaseEnabled: false);

        // Provision 3G Kitchen switch and 1G Unassigned switch + empty Bedroom room.
        await roomSvc.createRoom(houseId: 'house_demo', name: 'Bedroom');

        const sw3 = PhysicalDevice(
          deviceId: 'SV-SW3-KITCH',
          serialNumber: 'SN-KITCH-3G',
          deviceType: ScaleDeviceType.switchDevice,
          hardwareModel: 'SV-SW-3G',
          hardwareVersion: '1.0',
          gangCount: 3,
          claimStatus: DeviceClaimStatus.unclaimed,
          capabilities: DeviceCapabilities(relayControl: true),
          gangSpecs: <String, GangSpec>{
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
            'gang_3': GangSpec(
              gangId: 'gang_3',
              gangNumber: 3,
              hasRelay: true,
              hasMonitoring: false,
            ),
          },
        );
        const cr1 = PhysicalDevice(
          deviceId: 'SV-SW1-CR',
          serialNumber: 'SN-CR-1G',
          deviceType: ScaleDeviceType.switchDevice,
          hardwareModel: 'SV-SW-1G',
          hardwareVersion: '1.0',
          gangCount: 1,
          claimStatus: DeviceClaimStatus.unclaimed,
          capabilities: DeviceCapabilities(relayControl: true),
          gangSpecs: <String, GangSpec>{
            'gang_1': GangSpec(
              gangId: 'gang_1',
              gangNumber: 1,
              hasRelay: true,
              hasMonitoring: false,
            ),
          },
        );
        const monitorOnlySocket = PhysicalDevice(
          deviceId: 'SV-SKT1-MON',
          serialNumber: 'SN-MON-1G',
          deviceType: ScaleDeviceType.socket,
          hardwareModel: 'SV-MON-ONLY',
          hardwareVersion: '1.0',
          gangCount: 1,
          claimStatus: DeviceClaimStatus.unclaimed,
          capabilities: DeviceCapabilities(
            relayControl: false,
            electricityMonitoring: true,
          ),
          gangSpecs: <String, GangSpec>{
            'gang_1': GangSpec(
              gangId: 'gang_1',
              gangNumber: 1,
              hasRelay: false,
              hasMonitoring: true,
              sensorType: GangSensorType.pzem004t,
            ),
          },
        );

        registry.registerDemoProvisionedDevice(
          device: sw3,
          claimTokenHash: 'h3',
          normalizedSerial: 'SN-KITCH-3G',
        );
        registry.registerDemoProvisionedDevice(
          device: cr1,
          claimTokenHash: 'h1',
          normalizedSerial: 'SN-CR-1G',
        );
        registry.registerDemoProvisionedDevice(
          device: monitorOnlySocket,
          claimTokenHash: 'hm',
          normalizedSerial: 'SN-MON-1G',
        );

        final provider = DeviceProvider(
          authService: auth,
          registryService: registry,
          relayService: relay,
          roomService: roomSvc,
        );
        provider.attach();
        await tester.pump(const Duration(milliseconds: 30));

        await provider.registerDevice(
          device: sw3,
          customName: 'Kitchen Switch',
          roomId: 'room_kitchen',
          gangs: const <String, GangConfig>{
            'gang_1': GangConfig(gangId: 'gang_1', customName: 'Main Light'),
            'gang_2': GangConfig(gangId: 'gang_2', customName: 'Counter Light'),
            'gang_3': GangConfig(gangId: 'gang_3', customName: 'Dining Light'),
          },
        );
        await provider.registerDevice(
          device: cr1,
          customName: 'Comfort Room Light',
          roomId: null, // unassigned
          gangs: const <String, GangConfig>{
            'gang_1': GangConfig(gangId: 'gang_1', customName: 'CR Light'),
          },
        );
        await provider.registerDevice(
          device: monitorOnlySocket,
          customName: 'Fridge Sensor',
          roomId: 'room_kitchen',
          gangs: const <String, GangConfig>{
            'gang_1': GangConfig(gangId: 'gang_1', customName: 'Fridge Load'),
          },
        );
        await tester.pump(const Duration(milliseconds: 30));

        await tester.pumpWidget(
          ChangeNotifierProvider<DeviceProvider>.value(
            value: provider,
            child: const MaterialApp(home: DevicesScreen()),
          ),
        );
        await tester.pumpAndSettle();

        // All room filter chips visible (including empty Bedroom & Unassigned).
        expect(find.text('All (4)'), findsOneWidget);
        expect(find.text('Kitchen'), findsWidgets);
        expect(find.text('Bedroom'), findsOneWidget);

        // Filter to Kitchen: renders Kitchen Switch (3 gangs) + Fridge Sensor (no relay switch).
        await tester.tap(find.widgetWithText(ChoiceChip, 'Kitchen'));
        await tester.pumpAndSettle();
        expect(find.text('Kitchen Switch'), findsOneWidget);
        expect(find.text('Main Light'), findsOneWidget);
        expect(find.text('Counter Light'), findsOneWidget);
        expect(find.text('Dining Light'), findsOneWidget);
        expect(find.text('Monitoring only (no relay)'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('gang_switch_SV-SKT1-MON_gang_1')),
          findsNothing,
        );
        expect(find.text('Comfort Room Light'), findsNothing);

        // Filter to empty Bedroom room.
        await tester.tap(find.widgetWithText(ChoiceChip, 'Bedroom'));
        await tester.pumpAndSettle();
        expect(
          find.text('No devices assigned to Bedroom yet.'),
          findsOneWidget,
        );

        // Filter to Unassigned -> Comfort Room Light (1 gang).
        await tester.tap(find.widgetWithText(ChoiceChip, 'Unassigned (1)'));
        await tester.pumpAndSettle();
        expect(find.text('Comfort Room Light'), findsOneWidget);
        expect(find.text('CR Light'), findsOneWidget);

        // Switch back to All -> edit Comfort Room Light name & move to Bedroom via EditDeviceSheet.
        await tester.tap(find.widgetWithText(ChoiceChip, 'All (4)'));
        await tester.pumpAndSettle();

        final crCard = find.byKey(const ValueKey('device_card_SV-SW1-CR'));
        await tester.scrollUntilVisible(
          crCard,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        final editBtn = find.descendant(
          of: crCard,
          matching: find.byIcon(Icons.edit_outlined),
        );
        await tester.tap(editBtn);
        await tester.pumpAndSettle();

        expect(find.byType(EditDeviceSheet), findsOneWidget);
        await tester.enterText(
          find.widgetWithText(TextFormField, 'Device Name'),
          'Bathroom Switch Renamed',
        );
        await tester.enterText(
          find.widgetWithText(TextFormField, 'Gang 1 Label'),
          'Vanity Lamp',
        );
        await tester.tap(find.text('Save Changes'));
        await tester.pumpAndSettle();

        expect(find.text('Bathroom Switch Renamed'), findsOneWidget);
        expect(find.text('Vanity Lamp'), findsOneWidget);

        // Removing device removes it reactively from the UI.
        await provider.unregisterDevice('SV-SW1-CR');
        await tester.pumpAndSettle();
        expect(find.text('Bathroom Switch Renamed'), findsNothing);

        provider.dispose();
        registry.dispose();
        relay.dispose();
        roomSvc.dispose();
      },
    );

    testWidgets(
      'Regression check: MainNavScreen, DashboardScreen, AdminProvisioningProvider, SQLite & SyncManager remain intact',
      (WidgetTester tester) async {
        late LocalDatabase db;
        late SyncManager syncManager;
        late ConnectivityService conn;

        await tester.runAsync(() async {
          db = LocalDatabase(
            databaseFactoryOverride: databaseFactoryFfi,
            databasePathOverride: inMemoryDatabasePath,
          );
          await db.initialize();
          final dao = LocalDeviceDao(db);
          conn = ConnectivityService(
            checkConnectivityOverride: () async => <ConnectivityResult>[
              ConnectivityResult.wifi,
            ],
            onConnectivityChangedOverride:
                const Stream<List<ConnectivityResult>>.empty(),
          );
          syncManager = SyncManager(
            dao: dao,
            connectivity: conn,
            registryService: DeviceRegistryService(firebaseEnabled: false),
            roomService: RoomService(firebaseEnabled: false),
            relayService: RelayControlService(firebaseEnabled: false),
            firebaseEnabled: false,
          );
          await syncManager.initialize();
        });

        final auth = AuthService(firebaseEnabled: false);
        final firebaseSvc = FirebaseService(firebaseEnabled: false);
        final householdProvider = HouseholdProvider(
          authService: auth,
          firebaseService: firebaseSvc,
        )..attach();
        final registry = DeviceRegistryService(firebaseEnabled: false);
        final relay = RelayControlService(firebaseEnabled: false);
        final roomSvc = RoomService(firebaseEnabled: false);
        final deviceProvider = DeviceProvider(
          authService: auth,
          registryService: registry,
          relayService: relay,
          roomService: roomSvc,
        );
        final syncStatusProvider = SyncStatusProvider(syncManager: syncManager);
        final adminAuth = AdminAuthService(
          firebaseEnabled: false,
          demoIsAdmin: true,
        );
        final adminProvider = AdminProvisioningProvider(
          adminAuthService: adminAuth,
          provisioningService: DeviceProvisioningService(
            adminAuth: adminAuth,
            registryService: registry,
            connectivity: conn,
            firebaseEnabled: false,
          ),
          labelExporter: QrLabelExporter(),
        );

        await tester.pumpWidget(
          MultiProvider(
            providers: [
              Provider<AuthService>.value(value: auth),
              ChangeNotifierProvider<HouseholdProvider>.value(
                value: householdProvider,
              ),
              ChangeNotifierProvider<DeviceProvider>.value(
                value: deviceProvider,
              ),
              ChangeNotifierProvider<SyncStatusProvider>.value(
                value: syncStatusProvider,
              ),
              ChangeNotifierProvider<AdminProvisioningProvider>.value(
                value: adminProvider,
              ),
            ],
            child: const MaterialApp(home: MainNavScreen()),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(DashboardScreen), findsOneWidget);

        await tester.tap(find.text('Devices'));
        await tester.pumpAndSettle();
        expect(find.byType(DevicesScreen), findsOneWidget);
        expect(find.text('Add Device'), findsOneWidget);
        expect(find.text('Main Wall Switch'), findsOneWidget);

        await tester.runAsync(() async {
          await db.close();
        });
        adminProvider.dispose();
        syncStatusProvider.dispose();
        syncManager.dispose();
        conn.dispose();
        deviceProvider.dispose();
        householdProvider.dispose();
        registry.dispose();
        relay.dispose();
        roomSvc.dispose();
      },
    );
  });
}
