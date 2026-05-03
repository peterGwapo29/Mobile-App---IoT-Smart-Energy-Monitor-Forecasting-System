import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'firebase_options.dart';
import 'providers/household_provider.dart';
import 'screens/login_screen.dart';
import 'services/auth_service.dart';
import 'services/firebase_service.dart';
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
  runApp(ScaleVisionApp(firebaseEnabled: firebaseEnabled));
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
  const ScaleVisionApp({super.key, required this.firebaseEnabled});
  final bool firebaseEnabled;

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        Provider(create: (_) => AuthService(firebaseEnabled: firebaseEnabled)),
        Provider(
          create: (_) => FirebaseService(firebaseEnabled: firebaseEnabled),
        ),
        ChangeNotifierProvider(
          create: (context) => HouseholdProvider(
            authService: context.read<AuthService>(),
            firebaseService: context.read<FirebaseService>(),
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
