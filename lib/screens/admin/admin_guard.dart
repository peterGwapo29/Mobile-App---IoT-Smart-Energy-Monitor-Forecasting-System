import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../providers/admin_provisioning_provider.dart';

/// Route guard restricting administrative provisioning screens to authorized
/// administrators only.
class AdminGuard extends StatelessWidget {
  const AdminGuard({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Consumer<AdminProvisioningProvider>(
      builder: (context, admin, _) {
        if (admin.isCheckingAdmin) {
          return Scaffold(
            appBar: AppBar(title: const Text('Admin Access')),
            body: const Center(child: CircularProgressIndicator()),
          );
        }
        if (!admin.isAdmin) {
          return Scaffold(
            appBar: AppBar(title: const Text('Access Denied')),
            body: SafeArea(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.lock_outline,
                        size: 64,
                        color: Colors.red.shade700,
                      ),
                      const SizedBox(height: 16),
                      Text(
                        'Administrator Access Required',
                        style: Theme.of(context).textTheme.titleLarge,
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 8),
                      const Text(
                        'Your account is not authorized to access device provisioning.',
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 20),
                      FilledButton(
                        onPressed: () => Navigator.of(context).maybePop(),
                        child: const Text('Go Back'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        }
        return child;
      },
    );
  }
}
