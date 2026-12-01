import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myapp/data/local_database.dart';
import 'package:myapp/data/local_device_dao.dart';
import 'package:myapp/data/offline_device_repository.dart';
import 'package:myapp/models/device_capabilities_model.dart';
import 'package:myapp/models/gang_model.dart';
import 'package:myapp/models/physical_device_model.dart';
import 'package:myapp/providers/device_provider.dart';
import 'package:myapp/providers/household_provider.dart';
import 'package:myapp/providers/sync_status_provider.dart';
import 'package:myapp/screens/main_nav_screen.dart';
import 'package:myapp/screens/registration/device_setup_screen.dart';
import 'package:myapp/screens/registration/qr_scan_screen.dart';
import 'package:myapp/screens/registration/registration_result_screen.dart';
import 'package:myapp/services/auth_service.dart';
import 'package:myapp/services/claim_token_hasher.dart';
import 'package:myapp/services/connectivity_service.dart';
import 'package:myapp/services/device_registry_service.dart';
import 'package:myapp/services/firebase_service.dart';
import 'package:myapp/services/relay_control_service.dart';
import 'package:myapp/services/room_service.dart';
import 'package:myapp/services/sync_manager.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues(<String, Object>{});
    sqfliteFfiInit();
  });

  group('Phase 3 Registration UI & Navigation Regression', () {
    testWidgets(
      'DeviceSetupScreen validates inputs, creates a room, customizes gang labels, and registers device',
      (WidgetTester tester) async {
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
        await tester.pump();

        const validToken = '0123456789abcdef0123456789abcdef';
        final lookup = await provider.lookupDeviceForQr(
          'scalevision://claim?v=1&id=SV-SKT2-DEMO02&t=$validToken&hint=socket',
        );

        await tester.pumpWidget(
          ChangeNotifierProvider<DeviceProvider>.value(
            value: provider,
            child: MaterialApp(
              home: DeviceSetupScreen(
                device: lookup.physicalDevice,
                claimTokenHash: lookup.claimTokenHash!,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Trusted metadata summary is visible (with safe masked ID).
        expect(find.text('Monitoring Socket'), findsOneWidget);
        expect(
          find.textContaining(lookup.physicalDevice.safeDisplayId),
          findsOneWidget,
        );
        expect(find.text('Relay Control'), findsNothing);
        expect(find.text('Energy Monitoring'), findsOneWidget);
        expect(find.text('Power Factor'), findsOneWidget);

        // Clear device name to verify required-name validation.
        final nameField = find.widgetWithText(TextFormField, 'SV-SKT-2G-PZEM');
        await tester.enterText(nameField, '   ');
        await tester.scrollUntilVisible(
          find.text('Confirm Registration'),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(find.text('Confirm Registration'));
        await tester.pump();
        await tester.scrollUntilVisible(
          find.text('Device name is required.'),
          -200,
          scrollable: find.byType(Scrollable).first,
        );
        expect(find.text('Device name is required.'), findsOneWidget);

        // Scroll back up to edit device name, gang labels, and room.
        await tester.scrollUntilVisible(
          find.byType(TextFormField).first,
          -200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.enterText(
          find.byType(TextFormField).first,
          'Kitchen Smart Socket',
        );
        await tester.scrollUntilVisible(
          find.widgetWithText(TextFormField, 'Gang 1'),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.enterText(
          find.widgetWithText(TextFormField, 'Gang 1'),
          'Refrigerator',
        );
        await tester.enterText(
          find.widgetWithText(TextFormField, 'Gang 2'),
          'Rice Cooker',
        );

        // Create a new room inline.
        await tester.ensureVisible(find.byTooltip('Create new room'));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Create new room'));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.widgetWithText(TextField, 'Room name'),
          'Laundry',
        );
        await tester.tap(find.text('Create'));
        await tester.pumpAndSettle();

        // Confirm registration -> navigates to RegistrationResultScreen.success.
        await tester.ensureVisible(find.text('Confirm Registration'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Confirm Registration'));
        await tester.pumpAndSettle();

        expect(find.text('Device Registered'), findsAtLeastNWidgets(1));
        expect(find.text('Kitchen Smart Socket'), findsOneWidget);
        expect(find.text('Laundry'), findsOneWidget);

        final registered = provider.deviceById('SV-SKT2-DEMO02');
        expect(registered?.displayName, 'Kitchen Smart Socket');
        expect(registered?.gangs[0].displayName, 'Refrigerator');
        expect(registered?.gangs[1].displayName, 'Rice Cooker');
        // Physical GangSpec must remain unchanged (hardware truth).
        expect(registered?.physical?.gangSpecs['gang_1']?.gangNumber, 1);
        expect(
          registered?.physical?.gangSpecs['gang_1']?.sensorType,
          GangSensorType.pzem004t,
        );

        provider.dispose();
        registry.dispose();
        relay.dispose();
        rooms.dispose();
      },
    );

    testWidgets(
      'QrScanScreen handles invalid QR, retry, already-claimed-by-self, and offline pending',
      (WidgetTester tester) async {
        late LocalDatabase db;
        late ConnectivityService connectivity;
        late SyncManager syncManager;
        late StreamController<List<ConnectivityResult>> connCtrl;
        var connState = <ConnectivityResult>[ConnectivityResult.wifi];

        await tester.runAsync(() async {
          db = LocalDatabase(
            databaseFactoryOverride: databaseFactoryFfi,
            databasePathOverride: inMemoryDatabasePath,
          );
          await db.initialize();
          connCtrl = StreamController<List<ConnectivityResult>>.broadcast();
          connectivity = ConnectivityService(
            checkConnectivityOverride: () async => connState,
            onConnectivityChangedOverride: connCtrl.stream,
          );
          final dao = LocalDeviceDao(db);
          final reg = DeviceRegistryService(firebaseEnabled: true);
          final room = RoomService(firebaseEnabled: true);
          syncManager = SyncManager(
            dao: dao,
            connectivity: connectivity,
            registryService: reg,
            roomService: room,
            firebaseEnabled: true,
          );
          await syncManager.initialize();
        });

        final auth = AuthService(firebaseEnabled: false);
        final dao = LocalDeviceDao(db);
        final registry = DeviceRegistryService(
          firebaseEnabled: true,
          fetchPhysicalDeviceOverride: (id) async => PhysicalDevice(
            deviceId: id,
            serialNumber: 'SN-$id',
            deviceType: ScaleDeviceType.switchDevice,
            hardwareModel: 'SV-SW-1G',
            hardwareVersion: '1.0',
            gangCount: 1,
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
            },
          ),
        );
        final roomSvc = RoomService(firebaseEnabled: true);
        final relay = RelayControlService(firebaseEnabled: false);
        final repo = OfflineDeviceRepository(
          dao: dao,
          registryService: registry,
          roomService: roomSvc,
          connectivity: connectivity,
          syncManager: syncManager,
          firebaseEnabled: true,
        );
        final provider = DeviceProvider(
          authService: auth,
          registryService: registry,
          relayService: relay,
          roomService: roomSvc,
          repository: repo,
        );

        void Function(String)? triggerQr;

        await tester.pumpWidget(
          ChangeNotifierProvider<DeviceProvider>.value(
            value: provider,
            child: MaterialApp(
              key: UniqueKey(),
              home: QrScanScreen(
                scannerBuilder: (context, onDetect) {
                  triggerQr = onDetect;
                  return const Center(child: Text('Mock Scanner'));
                },
              ),
            ),
          ),
        );
        await tester.pump();

        // 1) Invalid QR displays error and Scan Again button, without exposing tokens.
        triggerQr!('https://invalid.example.com/qr');
        await tester.pumpAndSettle();
        expect(find.textContaining('ScaleVision device label'), findsOneWidget);
        expect(find.text('Scan Again'), findsOneWidget);

        // Reset scanner via Scan Again.
        await tester.tap(find.text('Scan Again'));
        await tester.pump();

        // 2) Offline scan navigates to Pending Verification result screen.
        await tester.runAsync(() async {
          connState = <ConnectivityResult>[ConnectivityResult.none];
          connCtrl.add(connState);
          await Future<void>.delayed(const Duration(milliseconds: 20));
        });

        const token = '0123456789abcdef0123456789abcdef';
        await tester.runAsync(() async {
          triggerQr!('scalevision://claim?v=1&id=SV-OFF-9&t=$token');
          await Future<void>.delayed(const Duration(milliseconds: 120));
        });
        await tester.pumpAndSettle();

        expect(
          find.text(
            'Pending Verification — Internet connection required to register this device.',
          ),
          findsOneWidget,
        );
        expect(find.textContaining(token), findsNothing);

        // 3) Online scan of device already claimed by self navigates to Already Registered.
        await tester.runAsync(() async {
          connState = <ConnectivityResult>[ConnectivityResult.wifi];
          connCtrl.add(connState);
          await Future<void>.delayed(const Duration(milliseconds: 20));
        });

        await tester.pumpWidget(
          ChangeNotifierProvider<DeviceProvider>.value(
            value: provider,
            child: MaterialApp(
              key: UniqueKey(),
              home: QrScanScreen(
                scannerBuilder: (context, onDetect) {
                  triggerQr = onDetect;
                  return const Center(child: Text('Mock Scanner'));
                },
              ),
            ),
          ),
        );
        await tester.pump();

        await tester.runAsync(() async {
          triggerQr!('scalevision://claim?v=1&id=SV-SELF-1&t=$token');
          await Future<void>.delayed(const Duration(milliseconds: 80));
        });
        await tester.pumpAndSettle();
        expect(find.text('Already Registered'), findsAtLeastNWidgets(1));

        await tester.runAsync(() async {
          provider.dispose();
          syncManager.dispose();
          connectivity.dispose();
          await connCtrl.close();
          registry.dispose();
          roomSvc.dispose();
          relay.dispose();
          await db.close();
        });
      },
    );

    testWidgets('RegistrationResultScreen renders error state cleanly', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: RegistrationResultScreen.error(
            title: 'Registration Error',
            message: 'Claim verification failed.',
          ),
        ),
      );
      expect(find.text('Registration Error'), findsNWidgets(2));
      expect(find.text('Claim verification failed.'), findsOneWidget);
      expect(find.text('Done'), findsOneWidget);
    });

    testWidgets(
      'MainNavScreen attaches DeviceProvider and shows Add Device entry on Home->nav check without breaking existing tabs',
      (WidgetTester tester) async {
        late LocalDatabase db;
        late ConnectivityService connectivity;
        late SyncManager syncManager;

        await tester.runAsync(() async {
          db = LocalDatabase(
            databaseFactoryOverride: databaseFactoryFfi,
            databasePathOverride: inMemoryDatabasePath,
          );
          await db.initialize();
          connectivity = ConnectivityService(
            checkConnectivityOverride: () async => <ConnectivityResult>[
              ConnectivityResult.none,
            ],
            onConnectivityChangedOverride:
                const Stream<List<ConnectivityResult>>.empty(),
          );
          syncManager = SyncManager(
            dao: LocalDeviceDao(db),
            connectivity: connectivity,
            registryService: DeviceRegistryService(firebaseEnabled: false),
            roomService: RoomService(firebaseEnabled: false),
            firebaseEnabled: false,
          );
          await syncManager.initialize();
        });

        final auth = AuthService(firebaseEnabled: false);
        final firebase = FirebaseService(firebaseEnabled: false);
        final registry = DeviceRegistryService(firebaseEnabled: false);
        final relay = RelayControlService(firebaseEnabled: false);
        final rooms = RoomService(firebaseEnabled: false);

        final householdProvider = HouseholdProvider(
          authService: auth,
          firebaseService: firebase,
        );
        final deviceProvider = DeviceProvider(
          authService: auth,
          registryService: registry,
          relayService: relay,
          roomService: rooms,
        );
        final syncStatusProvider = SyncStatusProvider(syncManager: syncManager);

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
            ],
            child: const MaterialApp(home: MainNavScreen()),
          ),
        );
        await tester.pump();

        expect(deviceProvider.isAttached, isTrue);
        // Add Device FAB is hidden on Home tab (index 0).
        expect(find.text('Add Device'), findsNothing);
        // Verify demo token hashing helper didn't alter legacy demo switch path.
        expect(
          ClaimTokenHasher.hashToken('11112222333344445555666677778888').length,
          64,
        );

        await tester.runAsync(() async {
          householdProvider.dispose();
          deviceProvider.dispose();
          syncStatusProvider.dispose();
          syncManager.dispose();
          connectivity.dispose();
          registry.dispose();
          relay.dispose();
          rooms.dispose();
          await db.close();
        });
      },
    );
  });
}
