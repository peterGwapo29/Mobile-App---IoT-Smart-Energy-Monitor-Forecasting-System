import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../models/physical_device_model.dart';
import '../../providers/admin_provisioning_provider.dart';
import '../../services/device_provisioning_service.dart';
import '../login_screen.dart';
import 'admin_create_device_screen.dart';
import 'admin_device_detail_screen.dart';
import 'admin_edit_device_screen.dart';
import 'admin_guard.dart';
import 'admin_qr_label_screen.dart';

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

  Future<void> _confirmAndDelete(
    BuildContext context,
    AdminProvisioningProvider admin,
    PhysicalDevice device,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: const Text('Delete Unclaimed Device'),
        content: Text(
          'Delete ${device.deviceId} (${device.serialNumber}) and invalidate its QR claim credential? This cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogCtx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red.shade700),
            onPressed: () => Navigator.of(dialogCtx).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    try {
      await admin.deleteDevice(device);
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '${device.deviceId} deleted and QR credential revoked.',
          ),
        ),
      );
    } on DeviceProvisioningException catch (e) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(e.message)));
    } catch (_) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Failed to delete device.')));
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
                IconButton(
                  tooltip: 'Logout admin',
                  icon: const Icon(Icons.logout),
                  onPressed: () async {
                    final navigator = Navigator.of(context);
                    await admin.logoutAdmin();
                    if (!context.mounted) return;
                    navigator.pushAndRemoveUntil(
                      MaterialPageRoute(builder: (_) => const LoginScreen()),
                      (_) => false,
                    );
                  },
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
                  if (admin.isDebugMockSession || !admin.isPersistingToFirebase)
                    Container(
                      width: double.infinity,
                      color: Colors.amber.shade100,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 8,
                      ),
                      child: const Row(
                        children: [
                          Icon(Icons.bug_report_outlined, size: 18),
                          SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Local Debug Mode (Offline Only) — Not saved to Firebase RTDB; cannot be scanned by live household accounts.',
                              style: TextStyle(fontSize: 12),
                            ),
                          ),
                        ],
                      ),
                    )
                  else
                    Container(
                      width: double.infinity,
                      color: Colors.green.shade50,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 8,
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.cloud_done_outlined,
                            size: 18,
                            color: Colors.green.shade700,
                          ),
                          const SizedBox(width: 8),
                          const Expanded(
                            child: Text(
                              'Live Firebase Registry Connected — Devices persist to Firebase RTDB.',
                              style: TextStyle(fontSize: 12),
                            ),
                          ),
                        ],
                      ),
                    ),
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
                              final canDelete =
                                  d.claimStatus != DeviceClaimStatus.claimed &&
                                  (d.ownerHouseId == null ||
                                      d.ownerHouseId!.isEmpty);
                              final canEdit =
                                  d.claimStatus != DeviceClaimStatus.revoked;
                              return Card(
                                key: ValueKey(
                                  'admin_device_card_${d.deviceId}',
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.only(bottom: 4),
                                  child: Column(
                                    children: [
                                      ListTile(
                                        title: Text(d.deviceId),
                                        subtitle: Text(
                                          '${d.deviceType.displayLabel} · ${d.hardwareModel}\nS/N: ${d.serialNumber} · ${d.gangCount} Gang${d.gangCount == 1 ? '' : 's'}',
                                        ),
                                        isThreeLine: true,
                                        trailing: Chip(
                                          label: Text(
                                            d.claimStatus.displayLabel,
                                          ),
                                          backgroundColor: _statusColor(
                                            d.claimStatus,
                                          ),
                                          visualDensity: VisualDensity.compact,
                                        ),
                                        onTap: () {
                                          Navigator.of(context).push(
                                            MaterialPageRoute(
                                              builder: (_) =>
                                                  AdminDeviceDetailScreen(
                                                    deviceId: d.deviceId,
                                                  ),
                                            ),
                                          );
                                        },
                                      ),
                                      Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 12,
                                        ),
                                        child: Row(
                                          children: [
                                            TextButton.icon(
                                              onPressed: () {
                                                Navigator.of(context).push(
                                                  MaterialPageRoute(
                                                    builder: (_) =>
                                                        AdminQrLabelScreen(
                                                          result: admin
                                                              .sessionQrFor(
                                                                d.deviceId,
                                                              ),
                                                          device: d,
                                                        ),
                                                  ),
                                                );
                                              },
                                              icon: const Icon(
                                                Icons.qr_code_2,
                                                size: 18,
                                              ),
                                              label: const Text('View QR'),
                                            ),
                                            TextButton.icon(
                                              onPressed: canEdit
                                                  ? () {
                                                      Navigator.of(
                                                        context,
                                                      ).push(
                                                        MaterialPageRoute(
                                                          builder: (_) =>
                                                              AdminEditDeviceScreen(
                                                                deviceId:
                                                                    d.deviceId,
                                                              ),
                                                        ),
                                                      );
                                                    }
                                                  : null,
                                              icon: const Icon(
                                                Icons.edit_outlined,
                                                size: 18,
                                              ),
                                              label: const Text('Edit'),
                                            ),
                                            const Spacer(),
                                            IconButton(
                                              tooltip: canDelete
                                                  ? 'Delete unclaimed device'
                                                  : 'Claimed devices cannot be deleted',
                                              icon: Icon(
                                                Icons.delete_outline,
                                                color: canDelete
                                                    ? Colors.red.shade700
                                                    : Colors.grey.shade400,
                                              ),
                                              onPressed: canDelete
                                                  ? () => _confirmAndDelete(
                                                      context,
                                                      admin,
                                                      d,
                                                    )
                                                  : null,
                                            ),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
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
