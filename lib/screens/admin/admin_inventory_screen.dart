import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../models/physical_device_model.dart';
import '../../providers/admin_provisioning_provider.dart';
import 'admin_create_device_screen.dart';
import 'admin_device_detail_screen.dart';
import 'admin_guard.dart';

/// Administrative device inventory screen for searching, filtering, creating,
/// and inspecting provisioned ScaleVision hardware.
class AdminInventoryScreen extends StatefulWidget {
  const AdminInventoryScreen({super.key});

  @override
  State<AdminInventoryScreen> createState() => _AdminInventoryScreenState();
}

class _AdminInventoryScreenState extends State<AdminInventoryScreen> {
  final _searchCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(context.read<AdminProvisioningProvider>().loadInventory());
    });
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Color _statusColor(DeviceClaimStatus status) {
    switch (status) {
      case DeviceClaimStatus.unclaimed:
        return Colors.green.shade100;
      case DeviceClaimStatus.claimed:
        return Colors.blue.shade100;
      case DeviceClaimStatus.disabled:
        return Colors.amber.shade100;
      case DeviceClaimStatus.revoked:
        return Colors.red.shade100;
      case DeviceClaimStatus.unknown:
        return Colors.grey.shade200;
    }
  }

  @override
  Widget build(BuildContext context) {
    return AdminGuard(
      child: Consumer<AdminProvisioningProvider>(
        builder: (context, admin, _) {
          final filtered = admin.filteredDevices;
          return Scaffold(
            appBar: AppBar(
              title: const Text('Device Provisioning'),
              actions: [
                IconButton(
                  tooltip: 'Refresh inventory',
                  icon: const Icon(Icons.refresh),
                  onPressed: admin.isLoading ? null : admin.loadInventory,
                ),
              ],
            ),
            floatingActionButton: FloatingActionButton.extended(
              onPressed: () {
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => const AdminCreateDeviceScreen(),
                  ),
                );
              },
              icon: const Icon(Icons.add),
              label: const Text('Provision Device'),
            ),
            body: SafeArea(
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                    child: TextField(
                      controller: _searchCtrl,
                      onChanged: admin.setSearchQuery,
                      decoration: InputDecoration(
                        hintText: 'Search by Device ID, serial, or model',
                        prefixIcon: const Icon(Icons.search),
                        suffixIcon: _searchCtrl.text.isNotEmpty
                            ? IconButton(
                                icon: const Icon(Icons.clear),
                                onPressed: () {
                                  _searchCtrl.clear();
                                  admin.setSearchQuery('');
                                },
                              )
                            : null,
                        border: const OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Row(
                      children: [
                        FilterChip(
                          label: const Text('All Status'),
                          selected: admin.statusFilter == null,
                          onSelected: (_) => admin.setStatusFilter(null),
                        ),
                        const SizedBox(width: 6),
                        ...<DeviceClaimStatus>[
                          DeviceClaimStatus.unclaimed,
                          DeviceClaimStatus.claimed,
                          DeviceClaimStatus.disabled,
                          DeviceClaimStatus.revoked,
                        ].map(
                          (status) => Padding(
                            padding: const EdgeInsets.only(right: 6),
                            child: FilterChip(
                              label: Text(status.displayLabel),
                              selected: admin.statusFilter == status,
                              onSelected: (selected) => admin.setStatusFilter(
                                selected ? status : null,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        DropdownButton<ScaleDeviceType?>(
                          value: admin.typeFilter,
                          hint: const Text('Type'),
                          underline: const SizedBox.shrink(),
                          items: const [
                            DropdownMenuItem(
                              value: null,
                              child: Text('All Types'),
                            ),
                            DropdownMenuItem(
                              value: ScaleDeviceType.switchDevice,
                              child: Text('Switch'),
                            ),
                            DropdownMenuItem(
                              value: ScaleDeviceType.socket,
                              child: Text('Socket'),
                            ),
                            DropdownMenuItem(
                              value: ScaleDeviceType.hybrid,
                              child: Text('Hybrid'),
                            ),
                          ],
                          onChanged: admin.setTypeFilter,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 6),
                  Expanded(
                    child: admin.isLoading && admin.devices.isEmpty
                        ? const Center(child: CircularProgressIndicator())
                        : admin.error != null && admin.devices.isEmpty
                        ? Center(
                            child: Padding(
                              padding: const EdgeInsets.all(24),
                              child: Text(
                                admin.error!,
                                textAlign: TextAlign.center,
                              ),
                            ),
                          )
                        : filtered.isEmpty
                        ? const Center(
                            child: Text('No provisioned devices match.'),
                          )
                        : ListView.builder(
                            padding: const EdgeInsets.fromLTRB(16, 4, 16, 88),
                            itemCount: filtered.length,
                            itemBuilder: (context, i) {
                              final d = filtered[i];
                              return Card(
                                child: ListTile(
                                  title: Text(d.deviceId),
                                  subtitle: Text(
                                    '${d.hardwareModel} · S/N: ${d.serialNumber} · ${d.gangCount}G',
                                  ),
                                  trailing: Chip(
                                    label: Text(d.claimStatus.displayLabel),
                                    backgroundColor: _statusColor(
                                      d.claimStatus,
                                    ),
                                    visualDensity: VisualDensity.compact,
                                  ),
                                  onTap: () {
                                    Navigator.of(context).push(
                                      MaterialPageRoute(
                                        builder: (_) => AdminDeviceDetailScreen(
                                          deviceId: d.deviceId,
                                        ),
                                      ),
                                    );
                                  },
                                ),
                              );
                            },
                          ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}
