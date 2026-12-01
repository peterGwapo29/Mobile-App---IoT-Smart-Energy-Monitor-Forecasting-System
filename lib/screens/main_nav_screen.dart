import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/admin_provisioning_provider.dart';
import '../providers/device_provider.dart';
import '../widgets/sync_status_banner.dart';
import 'registration/qr_scan_screen.dart';
import 'tabs/alerts_screen.dart';
import 'tabs/dashboard_screen.dart';
import 'tabs/devices_screen.dart';
import 'tabs/forecast_screen.dart';
import 'tabs/profile_screen.dart';

class MainNavScreen extends StatefulWidget {
  const MainNavScreen({super.key});

  @override
  State<MainNavScreen> createState() => _MainNavScreenState();
}

class _MainNavScreenState extends State<MainNavScreen> {
  int index = 0;
  final pages = const [
    DashboardScreen(),
    ForecastScreen(),
    DevicesScreen(),
    AlertsScreen(),
    ProfileScreen(),
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final deviceProvider = context.read<DeviceProvider>();
      if (!deviceProvider.isAttached) {
        deviceProvider.attach();
      }
      Provider.of<AdminProvisioningProvider?>(
        context,
        listen: false,
      )?.refreshAdminStatus();
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Column(
        children: [
          const SafeArea(bottom: false, child: SyncStatusBanner()),
          Expanded(child: pages[index]),
        ],
      ),
      floatingActionButton: index == 2
          ? FloatingActionButton.extended(
              onPressed: () {
                Navigator.of(
                  context,
                ).push(MaterialPageRoute(builder: (_) => const QrScanScreen()));
              },
              icon: const Icon(Icons.qr_code_scanner),
              label: const Text('Add Device'),
            )
          : null,
      bottomNavigationBar: NavigationBar(
        selectedIndex: index,
        onDestinationSelected: (i) => setState(() => index = i),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.home_outlined),
            selectedIcon: Icon(Icons.home),
            label: 'Home',
          ),
          NavigationDestination(
            icon: Icon(Icons.timeline_outlined),
            selectedIcon: Icon(Icons.timeline),
            label: 'Forecast',
          ),
          NavigationDestination(
            icon: Icon(Icons.devices_outlined),
            selectedIcon: Icon(Icons.devices),
            label: 'Devices',
          ),
          NavigationDestination(
            icon: Icon(Icons.notifications_none),
            selectedIcon: Icon(Icons.notifications),
            label: 'Alerts',
          ),
          NavigationDestination(
            icon: Icon(Icons.person_outline),
            selectedIcon: Icon(Icons.person),
            label: 'Profile',
          ),
        ],
      ),
    );
  }
}
