import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../providers/admin_provisioning_provider.dart';
import 'admin_inventory_screen.dart';

/// Mobile Admin Login screen supporting live Firebase Admin authentication
/// (persisting provisioned devices to Firebase RTDB) as well as a clearly
/// isolated `kDebugMode`-only local testing fallback.
class AdminLoginScreen extends StatefulWidget {
  const AdminLoginScreen({super.key});

  @override
  State<AdminLoginScreen> createState() => _AdminLoginScreenState();
}

class _AdminLoginScreenState extends State<AdminLoginScreen> {
  final _formKey = GlobalKey<FormState>();
  final _emailCtrl = TextEditingController();
  final _passwordCtrl = TextEditingController();
  bool _obscurePassword = true;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _emailCtrl.dispose();
    _passwordCtrl.dispose();
    super.dispose();
  }

  Future<void> _submitFirebaseAdmin() async {
    if (!_formKey.currentState!.validate()) return;
    final adminProvider = context.read<AdminProvisioningProvider>();
    if (!adminProvider.isFirebaseEnabled) {
      if (adminProvider.isDebugMockAllowed) {
        await _submitLocalDebug();
      } else {
        setState(() {
          _error = 'Firebase is not configured in this build.';
        });
      }
      return;
    }

    setState(() {
      _busy = true;
      _error = null;
    });

    final ok = await adminProvider.loginFirebaseAdmin(
      email: _emailCtrl.text.trim(),
      password: _passwordCtrl.text,
    );

    if (!mounted) return;
    if (!ok) {
      setState(() {
        _busy = false;
        _error =
            adminProvider.error ??
            'Unable to sign in as Firebase administrator.';
      });
      return;
    }

    setState(() => _busy = false);
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(builder: (_) => const AdminInventoryScreen()),
    );
  }

  Future<void> _submitLocalDebug() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _error = null;
    });

    final adminProvider = context.read<AdminProvisioningProvider>();
    final ok = await adminProvider.loginDebugAdmin(
      email: _emailCtrl.text.trim(),
      password: _passwordCtrl.text,
    );

    if (!mounted) return;
    if (!ok) {
      setState(() {
        _busy = false;
        _error = adminProvider.isDebugMockAllowed
            ? 'Invalid testing admin credentials.'
            : 'Debug admin login is disabled in release builds.';
      });
      return;
    }

    setState(() => _busy = false);
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(builder: (_) => const AdminInventoryScreen()),
    );
  }

  @override
  Widget build(BuildContext context) {
    final adminProvider = context.watch<AdminProvisioningProvider>();
    final firebaseAvailable = adminProvider.isFirebaseEnabled;
    final showDebugMock = adminProvider.isDebugMockAllowed;

    return Scaffold(
      appBar: AppBar(title: const Text('Admin Login')),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: Form(
                key: _formKey,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: firebaseAvailable
                            ? Colors.blue.shade50
                            : Colors.amber.shade50,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: firebaseAvailable
                              ? Colors.blue.shade200
                              : Colors.amber.shade300,
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            firebaseAvailable
                                ? Icons.cloud_done_outlined
                                : Icons.warning_amber_outlined,
                            color: firebaseAvailable
                                ? Colors.blue.shade700
                                : Colors.amber.shade800,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              firebaseAvailable
                                  ? 'Sign in with an authorized Firebase Admin account to save devices directly to Firebase RTDB for live household QR scanning.'
                                  : 'Firebase is disabled in this session. Use local debug mode below for offline-only testing.',
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 20),
                    TextFormField(
                      controller: _emailCtrl,
                      enabled: !_busy,
                      keyboardType: TextInputType.emailAddress,
                      textInputAction: TextInputAction.next,
                      decoration: const InputDecoration(
                        labelText: 'Admin Email',
                        border: OutlineInputBorder(),
                        prefixIcon: Icon(Icons.admin_panel_settings_outlined),
                      ),
                      validator: (v) => (v == null || v.trim().isEmpty)
                          ? 'Admin email is required.'
                          : null,
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: _passwordCtrl,
                      enabled: !_busy,
                      obscureText: _obscurePassword,
                      decoration: InputDecoration(
                        labelText: 'Password',
                        border: const OutlineInputBorder(),
                        prefixIcon: const Icon(Icons.lock_outline),
                        suffixIcon: IconButton(
                          icon: Icon(
                            _obscurePassword
                                ? Icons.visibility_outlined
                                : Icons.visibility_off_outlined,
                          ),
                          onPressed: () => setState(
                            () => _obscurePassword = !_obscurePassword,
                          ),
                        ),
                      ),
                      validator: (v) => (v == null || v.isEmpty)
                          ? 'Password is required.'
                          : null,
                    ),
                    if (_error != null) ...[
                      const SizedBox(height: 12),
                      Text(
                        _error!,
                        style: TextStyle(color: Colors.red.shade800),
                      ),
                    ],
                    const SizedBox(height: 18),
                    FilledButton.icon(
                      onPressed: _busy ? null : _submitFirebaseAdmin,
                      icon: _busy
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.login),
                      label: Text(_busy ? 'Signing in...' : 'Login as Admin'),
                    ),
                    if (showDebugMock) ...[
                      const SizedBox(height: 20),
                      const Divider(),
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: Colors.amber.shade50,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: Colors.amber.shade300),
                        ),
                        child: const Row(
                          children: [
                            Icon(
                              Icons.bug_report_outlined,
                              color: Colors.amber,
                            ),
                            SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                'Development Testing Only (Offline Local Store): devices created here are stored in RAM only — NOT saved to Firebase RTDB — and cannot be scanned by live Firebase household accounts.',
                                style: TextStyle(fontSize: 12),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 10),
                      OutlinedButton.icon(
                        onPressed: _busy ? null : _submitLocalDebug,
                        icon: const Icon(Icons.bug_report_outlined),
                        label: const Text(
                          'Use Local Debug Admin (Offline Only)',
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
