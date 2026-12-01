import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/admin_provisioning_provider.dart';
import '../providers/household_provider.dart';
import '../services/auth_service.dart';
import '../services/firebase_service.dart';
import 'admin/admin_login_screen.dart';
import 'main_nav_screen.dart';

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _nickname = TextEditingController();
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _confirmPassword = TextEditingController();
  bool _isRegister = false;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final auth = context.read<AuthService>();
      if (!auth.isDemoMode && auth.currentUser != null) {
        context.read<HouseholdProvider>().attach();
        Navigator.of(context).pushReplacement(
          MaterialPageRoute(builder: (_) => const MainNavScreen()),
        );
      }
    });
  }

  Future<void> _submit() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final auth = context.read<AuthService>();
      final firebaseService = context.read<FirebaseService>();
      final wasRegister = _isRegister;
      if (_isRegister) {
        final nick = _nickname.text.trim();
        if (nick.isEmpty) {
          throw Exception('nickname-required');
        }
        if (_password.text.trim().length < 6) {
          throw Exception('weak-password');
        }
        if (_password.text.trim() != _confirmPassword.text.trim()) {
          throw Exception('password-mismatch');
        }
        await auth.register(_email.text.trim(), _password.text.trim());
        await auth.updateDisplayName(_nickname.text);
      } else {
        await auth.login(_email.text.trim(), _password.text.trim());
      }
      if (wasRegister && !auth.isDemoMode && auth.currentUser != null) {
        await firebaseService.ensureHouseholdProfile(
          houseId: auth.currentUser!.uid,
          email: _email.text.trim(),
          nickname: _nickname.text.trim(),
        );
      } else if (wasRegister && auth.isDemoMode) {
        throw Exception('demo-mode-no-save');
      }
      if (!mounted) return;
      context.read<HouseholdProvider>().attach();
      // Do not block login on forecast errors.
      await context.read<HouseholdProvider>().runForecastAndSave();
      if (!mounted) return;
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(builder: (_) => const MainNavScreen()),
      );
    } on Exception catch (e) {
      final msg = e.toString();
      if (msg.contains('invalid-email')) {
        setState(
          () =>
              _error = 'Please enter a valid email (example: name@gmail.com).',
        );
      } else if (msg.contains('nickname-required')) {
        setState(() => _error = 'Please enter a nickname.');
      } else if (msg.contains('password-mismatch')) {
        setState(() => _error = 'Passwords do not match.');
      } else if (msg.contains('wrong-password')) {
        setState(() => _error = 'Wrong password.');
      } else if (msg.contains('user-not-found')) {
        setState(() => _error = 'No account found for this email.');
      } else if (msg.contains('email-already-in-use')) {
        setState(() => _error = 'This email is already registered.');
      } else if (msg.contains('weak-password')) {
        setState(() => _error = 'Password is too weak (use at least 6 chars).');
      } else if (msg.contains('network-request-failed')) {
        setState(() => _error = 'Network error. Check internet connection.');
      } else if (msg.contains('CONFIGURATION_NOT_FOUND') ||
          msg.contains('configuration-not-found')) {
        setState(
          () => _error =
              'Firebase Authentication is not configured. Enable Email/Password in Firebase Console.',
        );
      } else if (msg.contains('demo-mode-no-save')) {
        setState(
          () => _error =
              'Registration ran in demo mode, so no account was saved to Firebase.',
        );
      } else if (msg.contains('db-write-failed:permission-denied')) {
        setState(
          () => _error =
              'Database write denied. Check Realtime Database Rules and sign-in state.',
        );
      } else if (msg.contains('db-write-failed')) {
        setState(
          () =>
              _error = 'Account created, but profile save to database failed.',
        );
      } else {
        setState(() => _error = msg);
      }
    } catch (e) {
      setState(() => _error = 'Unexpected error: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final auth = context.read<AuthService>();
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'ScaleVision',
                    style: Theme.of(context).textTheme.headlineMedium,
                  ),
                  const SizedBox(height: 16),
                  if (auth.isDemoMode)
                    Container(
                      width: double.infinity,
                      margin: const EdgeInsets.only(bottom: 12),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: Colors.amber.shade100,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: const Text(
                        'Firebase is not configured yet. Running in offline demo mode.',
                      ),
                    ),
                  if (_isRegister) ...[
                    TextField(
                      controller: _nickname,
                      decoration: const InputDecoration(labelText: 'Nickname'),
                      textInputAction: TextInputAction.next,
                    ),
                    const SizedBox(height: 12),
                  ],
                  TextField(
                    controller: _email,
                    decoration: const InputDecoration(labelText: 'Email'),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _password,
                    decoration: const InputDecoration(labelText: 'Password'),
                    obscureText: true,
                  ),
                  if (_isRegister) ...[
                    const SizedBox(height: 12),
                    TextField(
                      controller: _confirmPassword,
                      decoration: const InputDecoration(
                        labelText: 'Confirm Password',
                      ),
                      obscureText: true,
                    ),
                  ],
                  const SizedBox(height: 12),
                  if (_error != null)
                    Text(_error!, style: const TextStyle(color: Colors.red)),
                  const SizedBox(height: 8),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      onPressed: _busy ? null : _submit,
                      child: Text(
                        _busy
                            ? 'Please wait...'
                            : (_isRegister ? 'Register' : 'Login'),
                      ),
                    ),
                  ),
                  if (auth.isDemoMode)
                    TextButton(
                      onPressed: _busy
                          ? null
                          : () async {
                              await _submit();
                            },
                      child: const Text('Continue with Demo Data'),
                    ),
                  TextButton(
                    onPressed: _busy
                        ? null
                        : () => setState(() => _isRegister = !_isRegister),
                    child: Text(
                      _isRegister
                          ? 'Have an account? Login'
                          : 'No account? Register',
                    ),
                  ),
                  if (Provider.of<AdminProvisioningProvider?>(context) !=
                      null) ...[
                    const SizedBox(height: 8),
                    TextButton.icon(
                      onPressed: _busy
                          ? null
                          : () {
                              Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (_) => const AdminLoginScreen(),
                                ),
                              );
                            },
                      icon: const Icon(
                        Icons.admin_panel_settings_outlined,
                        size: 18,
                      ),
                      label: const Text('Admin Login'),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
