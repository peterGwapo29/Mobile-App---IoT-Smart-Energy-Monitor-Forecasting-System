import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'data/local_database.dart';
import 'data/local_device_dao.dart';
import 'data/offline_device_repository.dart';
import 'firebase_options.dart';
import 'providers/device_provider.dart';
import 'providers/household_provider.dart';
import 'providers/admin_provisioning_provider.dart';
import 'providers/sync_status_provider.dart';
import 'screens/login_screen.dart';
import 'services/admin_auth_service.dart';
import 'services/auth_service.dart';
import 'services/connectivity_service.dart';
import 'services/device_provisioning_service.dart';
import 'services/device_registry_service.dart';
import 'services/firebase_service.dart';
import 'services/qr_label_exporter.dart';
import 'services/relay_control_service.dart';
import 'services/room_service.dart';
import 'services/sync_manager.dart';
import 'services/voice_speech_service.dart';
import 'theme/scale_theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  var firebaseEnabled = false;
  try {
    final opts = DefaultFirebaseOptions.currentPlatform;
    final looksPlaceholder = _looksLikePlaceholder(opts);
    if (!looksPlaceholder) {
      if (Firebase.apps.isEmpty) {
        await Firebase.initializeApp(options: opts);
      }
      firebaseEnabled = true;
    } else {
      firebaseEnabled = false;
    }
  } catch (e, st) {
    debugPrint('Firebase not configured yet. Starting demo mode. $e\n$st');
  }

  final localDatabase = LocalDatabase();
  await localDatabase.initialize();

  runApp(
    ScaleVisionApp(
      firebaseEnabled: firebaseEnabled,
      localDatabase: localDatabase,
    ),
  );
}

bool _looksLikePlaceholder(FirebaseOptions o) {
  bool bad(String? s) =>
      s == null || s.isEmpty || s.toUpperCase().contains('REPLACE');
  return bad(o.apiKey) ||
      bad(o.projectId) ||
      bad(o.appId) ||
      (o.authDomain != null && bad(o.authDomain));
}

class ScaleVisionApp extends StatelessWidget {
  const ScaleVisionApp({
    super.key,
    required this.firebaseEnabled,
    this.localDatabase,
  });
  final bool firebaseEnabled;
  final LocalDatabase? localDatabase;

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        Provider(create: (_) => localDatabase ?? LocalDatabase()),
        Provider(
          create: (context) => LocalDeviceDao(context.read<LocalDatabase>()),
        ),
        Provider(
          create: (_) => ConnectivityService(),
          dispose: (_, service) => service.dispose(),
        ),
        Provider(create: (_) => AuthService(firebaseEnabled: firebaseEnabled)),
        Provider(
          create: (_) => FirebaseService(firebaseEnabled: firebaseEnabled),
        ),
        Provider(
          create: (_) =>
              DeviceRegistryService(firebaseEnabled: firebaseEnabled),
          dispose: (_, service) => service.dispose(),
        ),
        Provider(
          create: (_) => RelayControlService(firebaseEnabled: firebaseEnabled),
          dispose: (_, service) => service.dispose(),
        ),
        Provider(
          create: (_) => RoomService(firebaseEnabled: firebaseEnabled),
          dispose: (_, service) => service.dispose(),
        ),
        Provider(
          create: (context) {
            final manager = SyncManager(
              dao: context.read<LocalDeviceDao>(),
              connectivity: context.read<ConnectivityService>(),
              registryService: context.read<DeviceRegistryService>(),
              roomService: context.read<RoomService>(),
              relayService: context.read<RelayControlService>(),
              firebaseEnabled: firebaseEnabled,
            );
            unawaited(manager.initialize());
            return manager;
          },
          dispose: (_, manager) => manager.dispose(),
        ),
        Provider(
          create: (context) => OfflineDeviceRepository(
            dao: context.read<LocalDeviceDao>(),
            registryService: context.read<DeviceRegistryService>(),
            roomService: context.read<RoomService>(),
            connectivity: context.read<ConnectivityService>(),
            syncManager: context.read<SyncManager>(),
            relayService: context.read<RelayControlService>(),
            firebaseEnabled: firebaseEnabled,
          ),
        ),
        ChangeNotifierProvider(
          create: (context) =>
              SyncStatusProvider(syncManager: context.read<SyncManager>()),
        ),
        ChangeNotifierProvider(
          create: (context) => HouseholdProvider(
            authService: context.read<AuthService>(),
            firebaseService: context.read<FirebaseService>(),
          ),
        ),
        ChangeNotifierProvider(
          create: (context) => DeviceProvider(
            authService: context.read<AuthService>(),
            registryService: context.read<DeviceRegistryService>(),
            relayService: context.read<RelayControlService>(),
            roomService: context.read<RoomService>(),
            repository: context.read<OfflineDeviceRepository>(),
          ),
        ),
        Provider(
          create: (_) => AdminAuthService(firebaseEnabled: firebaseEnabled),
        ),
        Provider(
          create: (_) => VoiceSpeechService(),
          dispose: (_, service) => service.dispose(),
        ),
        Provider(create: (_) => QrLabelExporter()),
        Provider(
          create: (context) => DeviceProvisioningService(
            adminAuth: context.read<AdminAuthService>(),
            registryService: context.read<DeviceRegistryService>(),
            connectivity: context.read<ConnectivityService>(),
            firebaseEnabled: firebaseEnabled,
          ),
        ),
        ChangeNotifierProvider(
          create: (context) => AdminProvisioningProvider(
            adminAuthService: context.read<AdminAuthService>(),
            provisioningService: context.read<DeviceProvisioningService>(),
            labelExporter: context.read<QrLabelExporter>(),
          ),
        ),
      ],
      child: MaterialApp(
        title: 'ScaleVision',
        debugShowCheckedModeBanner: false,
        theme: buildScaleTheme(),
        home: const LoginScreen(),
      ),
    );
  }
}
