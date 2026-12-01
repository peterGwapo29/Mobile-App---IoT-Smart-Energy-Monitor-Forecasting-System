import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myapp/data/local_database.dart';
import 'package:myapp/data/local_device_dao.dart';
import 'package:myapp/providers/household_provider.dart';
import 'package:myapp/providers/sync_status_provider.dart';
import 'package:myapp/services/auth_service.dart';
import 'package:myapp/services/connectivity_service.dart';
import 'package:myapp/services/device_registry_service.dart';
import 'package:myapp/services/firebase_service.dart';
import 'package:myapp/services/relay_control_service.dart';
import 'package:myapp/services/room_service.dart';
import 'package:myapp/services/sync_manager.dart';
import 'package:myapp/widgets/sync_status_banner.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues(<String, Object>{});
    sqfliteFfiInit();
  });

  group('Phase 2 Regression Tests', () {
    test('AuthService demo login and houseId scoping remain intact', () async {
      final auth = AuthService(firebaseEnabled: false);
      expect(auth.isDemoMode, isTrue);
      expect(auth.houseId, 'house_demo');

      await auth.login('peter@example.com', 'secret123');
      expect(auth.houseId, 'peter_example_com');

      await auth.logout();
      expect(auth.houseId, 'house_demo');
    });

    test(
      'HouseholdProvider attaches in demo mode and toggles legacy demo relay',
      () async {
        final auth = AuthService(firebaseEnabled: false);
        final firebase = FirebaseService(firebaseEnabled: false);
        final provider = HouseholdProvider(
          authService: auth,
          firebaseService: firebase,
        );

        provider.attach();
        await Future<void>.delayed(const Duration(milliseconds: 20));

        expect(provider.nodes, isNotEmpty);
        expect(provider.todayKwhDisplay, greaterThan(0));

        await provider.toggleRelay('switch_node_1', false);
        provider.dispose();
      },
    );

    test('Legacy Switch 1 and Switch 2 RTDB paths remain unchanged', () async {
      final relay = RelayControlService(firebaseEnabled: false);
      expect(
        RelayControlService.resolveRelayCommandPath(
          deviceId: 'any',
          gangId: 'gang_1',
          legacyRelayPath: 'switches/switch_gang_1/relayCmd',
        ),
        'switches/switch_gang_1/relayCmd',
      );
      expect(
        RelayControlService.resolveRelayCommandPath(
          deviceId: 'any',
          gangId: 'gang_2',
          legacyRelayPath: 'switches/switch_gang_2/relayCmd',
        ),
        'switches/switch_gang_2/relayCmd',
      );

      final values = <bool>[];
      final sub = relay
          .watchGangRelayCommand(
            deviceId: 'legacy',
            gangId: 'gang_1',
            legacyRelayPath: 'switches/switch_gang_1/relayCmd',
          )
          .listen(values.add);

      await relay.setGangRelay(
        deviceId: 'legacy',
        gangId: 'gang_1',
        state: true,
        legacyRelayPath: 'switches/switch_gang_1/relayCmd',
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(values.last, isTrue);

      await sub.cancel();
      relay.dispose();
    });

    testWidgets(
      'SyncStatusBanner displays offline and demo states appropriately',
      (WidgetTester tester) async {
        late LocalDatabase db;
        late StreamController<List<ConnectivityResult>> connectivityController;
        late ConnectivityService connectivity;
        late SyncManager manager;

        await tester.runAsync(() async {
          db = LocalDatabase(
            databaseFactoryOverride: databaseFactoryFfi,
            databasePathOverride: inMemoryDatabasePath,
          );
          await db.initialize();
          final dao = LocalDeviceDao(db);

          connectivityController =
              StreamController<List<ConnectivityResult>>.broadcast();
          connectivity = ConnectivityService(
            checkConnectivityOverride: () async => <ConnectivityResult>[
              ConnectivityResult.none,
            ],
            onConnectivityChangedOverride: connectivityController.stream,
          );

          manager = SyncManager(
            dao: dao,
            connectivity: connectivity,
            registryService: DeviceRegistryService(firebaseEnabled: true),
            roomService: RoomService(firebaseEnabled: true),
            firebaseEnabled: true,
          );
          await manager.initialize();
        });

        final statusProvider = SyncStatusProvider(syncManager: manager);

        await tester.pumpWidget(
          ChangeNotifierProvider<SyncStatusProvider>.value(
            value: statusProvider,
            child: const MaterialApp(home: Scaffold(body: SyncStatusBanner())),
          ),
        );
        await tester.pump();

        expect(find.textContaining('Offline'), findsOneWidget);

        statusProvider.dispose();
        await tester.runAsync(() async {
          manager.dispose();
          connectivity.dispose();
          await connectivityController.close();
          await db.close();
        });
      },
    );
  });
}
