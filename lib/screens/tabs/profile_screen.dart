import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../constants/billing.dart';
import '../../providers/admin_provisioning_provider.dart';
import '../../providers/household_provider.dart';
import '../../services/auth_service.dart';
import '../admin/admin_inventory_screen.dart';
import '../login_screen.dart';

class ProfileScreen extends StatefulWidget {
  const ProfileScreen({super.key});

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      Provider.of<AdminProvisioningProvider?>(
        context,
        listen: false,
      )?.refreshAdminStatus();
    });
  }

  Future<void> _exportCsv(BuildContext context, HouseholdProvider p) async {
    final rows = <List<dynamic>>[
      ['node_id', 'label', 'type', 'watts', 'kwh'],
      ...p.nodes.map(
        (n) => [n.id, n.label, n.type, n.currentWatts, n.totalKwh],
      ),
    ];
    final csv = rows
        .map(
          (r) =>
              r.map((e) => '"${e.toString().replaceAll('"', '""')}"').join(','),
        )
        .join('\n');
    final dir = await getTemporaryDirectory();
    final file = File('${dir.path}/scalevision_export.csv');
    await file.writeAsString(csv);
    await SharePlus.instance.share(
      ShareParams(files: [XFile(file.path)], text: 'ScaleVision export'),
    );
  }

  @override
  Widget build(BuildContext context) {
    final adminProvider = Provider.of<AdminProvisioningProvider?>(context);
    return Consumer<HouseholdProvider>(
      builder: (context, p, _) {
        final day = DateTime.now().day.clamp(1, 31);
        final monthKwh =
            p.realtimeMonitoring.monthKwh ?? p.todayKwhDisplay * (30 / day);
        final monthlyAvg = monthKwh / 30;
        final savings = (monthlyAvg * 30 * kElectricityRatePhpPerKwh) * 0.08;
        return Scaffold(
          appBar: AppBar(title: const Text('Profile')),
          body: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Card(
                child: ListTile(
                  title: Text('Household ID: ${p.houseId}'),
                  subtitle: Text(
                    'Monthly avg ${monthlyAvg.toStringAsFixed(2)} kWh/day\nSavings vs last month ~ ₱${savings.toStringAsFixed(2)}',
                  ),
                ),
              ),
              Card(
                child: Column(
                  children: [
                    ListTile(
                      leading: const Icon(Icons.tune),
                      title: const Text('Notification thresholds'),
                      onTap: () => ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('Configure ESP32 thresholds in RTDB'),
                        ),
                      ),
                    ),
                    const Divider(height: 1),
                    ListTile(
                      leading: const Icon(Icons.download),
                      title: const Text('Export data (CSV)'),
                      onTap: () => _exportCsv(context, p),
                    ),
                    if (adminProvider?.isAdmin == true) ...[
                      const Divider(height: 1),
                      ListTile(
                        leading: const Icon(Icons.admin_panel_settings),
                        title: const Text('Device Provisioning (Admin)'),
                        subtitle: const Text('Manage hardware & QR labels'),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () {
                          Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => const AdminInventoryScreen(),
                            ),
                          );
                        },
                      ),
                    ],
                    const Divider(height: 1),
                    ListTile(
                      leading: const Icon(Icons.logout),
                      title: const Text('Logout'),
                      onTap: () async {
                        Provider.of<AdminProvisioningProvider?>(
                          context,
                          listen: false,
                        )?.clearSession();
                        await context.read<AuthService>().logout();
                        if (!context.mounted) return;
                        Navigator.of(context).pushAndRemoveUntil(
                          MaterialPageRoute(
                            builder: (_) => const LoginScreen(),
                          ),
                          (_) => false,
                        );
                      },
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
