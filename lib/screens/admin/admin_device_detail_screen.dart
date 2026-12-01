import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../../models/physical_device_model.dart';
import '../../providers/admin_provisioning_provider.dart';
import '../../services/device_capability_resolver.dart';
import '../../services/device_provisioning_service.dart';
import 'admin_guard.dart';

/// Displays trusted physical device metadata, ownership status (for authorized
/// admins), and lifecycle management actions (Disable / Re-enable / Revoke).
class AdminDeviceDetailScreen extends StatefulWidget {
  const AdminDeviceDetailScreen({super.key, required this.deviceId});

  final String deviceId;

  @override
  State<AdminDeviceDetailScreen> createState() =>
      _AdminDeviceDetailScreenState();
}

class _AdminDeviceDetailScreenState extends State<AdminDeviceDetailScreen> {
  bool _busy = false;

  Future<void> _confirmAndUpdateStatus({
    required PhysicalDevice device,
    required DeviceClaimStatus targetStatus,
    required String actionLabel,
    required String warningText,
  }) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('$actionLabel Device'),
        content: Text(warningText),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(actionLabel),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;
    setState(() => _busy = true);
    final provider = context.read<AdminProvisioningProvider>();

    try {
      switch (targetStatus) {
        case DeviceClaimStatus.disabled:
          await provider.disableDevice(device);
        case DeviceClaimStatus.unclaimed:
          await provider.enableDevice(device);
        case DeviceClaimStatus.revoked:
          await provider.revokeDevice(device);
        default:
          break;
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Device status updated to ${targetStatus.displayLabel}.',
          ),
        ),
      );
    } on DeviceProvisioningException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(e.message)));
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Failed to update device status.')),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _formatMs(int? ms) {
    if (ms == null || ms <= 0) return '—';
    return DateFormat.yMd().add_jm().format(
      DateTime.fromMillisecondsSinceEpoch(ms),
    );
  }

  List<String> _capabilityLabels(PhysicalDevice device) {
    final c = DeviceCapabilityResolver.resolveCapabilities(device.deviceType);
    return <String>[
      if (c.relayControl) 'Relay Control',
      if (c.electricityMonitoring) 'Electricity Monitoring',
      if (c.voltageMonitoring) 'Voltage',
      if (c.currentMonitoring) 'Current',
      if (c.activePowerMonitoring) 'Active Power',
      if (c.energyMonitoring) 'Active Energy',
      if (c.powerFactorMonitoring) 'Power Factor',
      if (c.frequencyMonitoring) 'Frequency',
    ];
  }

  @override
  Widget build(BuildContext context) {
    return AdminGuard(
      child: Consumer<AdminProvisioningProvider>(
        builder: (context, provider, _) {
          final device = provider.findById(widget.deviceId);
          if (device == null) {
            return Scaffold(
              appBar: AppBar(title: const Text('Device Details')),
              body: const Center(child: Text('Device not found in inventory.')),
            );
          }

          final capabilities = _capabilityLabels(device);
          final canDisable =
              device.claimStatus == DeviceClaimStatus.unclaimed ||
              device.claimStatus == DeviceClaimStatus.claimed;
          final canEnable =
              device.claimStatus == DeviceClaimStatus.disabled &&
              (device.ownerHouseId == null || device.ownerHouseId!.isEmpty);
          final canRevoke = device.claimStatus != DeviceClaimStatus.revoked;

          return Scaffold(
            appBar: AppBar(title: Text(device.deviceId)),
            body: SafeArea(
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  device.inventoryLabel ?? device.hardwareModel,
                                  style: Theme.of(
                                    context,
                                  ).textTheme.titleMedium,
                                ),
                              ),
                              Chip(
                                label: Text(device.claimStatus.displayLabel),
                                visualDensity: VisualDensity.compact,
                              ),
                            ],
                          ),
                          const Divider(height: 20),
                          _RowItem('Device ID', device.deviceId),
                          _RowItem('Serial Number', device.serialNumber),
                          _RowItem(
                            'Device Type',
                            device.deviceType.displayLabel,
                          ),
                          _RowItem('Model', device.hardwareModel),
                          _RowItem('Hardware Version', device.hardwareVersion),
                          _RowItem(
                            'Firmware Version',
                            device.firmwareVersion ?? '—',
                          ),
                          _RowItem('Gang Count', '${device.gangCount}'),
                          _RowItem(
                            'Provisioned By',
                            device.provisionedBy ?? '—',
                          ),
                          _RowItem('Created At', _formatMs(device.createdAt)),
                          _RowItem('Updated At', _formatMs(device.updatedAt)),
                          _RowItem(
                            'Claimed Household',
                            device.ownerHouseId ?? 'Unclaimed',
                          ),
                          _RowItem('Claimed At', _formatMs(device.claimedAt)),
                          if (device.disabledAt != null)
                            _RowItem(
                              'Disabled At',
                              _formatMs(device.disabledAt),
                            ),
                          if (device.revokedAt != null)
                            _RowItem('Revoked At', _formatMs(device.revokedAt)),
                          if (device.hardwareNotes != null)
                            _RowItem('Notes', device.hardwareNotes!),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Capabilities',
                            style: Theme.of(context).textTheme.titleSmall,
                          ),
                          const SizedBox(height: 8),
                          if (capabilities.isEmpty)
                            const Text('No capabilities declared')
                          else
                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: capabilities
                                  .map(
                                    (c) => Chip(
                                      label: Text(c),
                                      visualDensity: VisualDensity.compact,
                                    ),
                                  )
                                  .toList(),
                            ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Physical Gang Specifications',
                            style: Theme.of(context).textTheme.titleSmall,
                          ),
                          const SizedBox(height: 8),
                          ...device.orderedGangSpecs.map((spec) {
                            final hasRelay =
                                DeviceCapabilityResolver.supportsRelayControl(
                                  device.deviceType,
                                  gangHasRelay: spec.hasRelay,
                                );
                            final hasMonitoring =
                                DeviceCapabilityResolver.supportsEnergyMonitoring(
                                  device.deviceType,
                                  gangHasMonitoring: spec.hasMonitoring,
                                );
                            final sensorUid = spec.monitoringSerialNumber
                                ?.trim();
                            return ListTile(
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              title: Text(
                                '${spec.gangId} (Gang ${spec.gangNumber})',
                              ),
                              subtitle: Text(
                                'Sensor UID: ${(sensorUid != null && sensorUid.isNotEmpty) ? sensorUid : "—"} · Relay: ${hasRelay ? "Enabled" : "Disabled"} · Monitoring: ${hasMonitoring ? "Enabled" : "Disabled"}',
                              ),
                            );
                          }),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'Status Management',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 8),
                  if (canEnable)
                    FilledButton.icon(
                      onPressed: _busy
                          ? null
                          : () => _confirmAndUpdateStatus(
                              device: device,
                              targetStatus: DeviceClaimStatus.unclaimed,
                              actionLabel: 'Re-enable',
                              warningText:
                                  'Re-enable ${device.deviceId} as Unclaimed so a household can scan and claim it?',
                            ),
                      icon: const Icon(Icons.check_circle_outline),
                      label: const Text('Re-enable (Unclaimed)'),
                    ),
                  if (canDisable) ...[
                    const SizedBox(height: 8),
                    OutlinedButton.icon(
                      onPressed: _busy
                          ? null
                          : () => _confirmAndUpdateStatus(
                              device: device,
                              targetStatus: DeviceClaimStatus.disabled,
                              actionLabel: 'Disable',
                              warningText:
                                  'Disable ${device.deviceId}? Disabled devices cannot be registered by households.',
                            ),
                      icon: const Icon(Icons.block_outlined),
                      label: const Text('Disable Device'),
                    ),
                  ],
                  if (canRevoke) ...[
                    const SizedBox(height: 8),
                    FilledButton.tonalIcon(
                      style: FilledButton.styleFrom(
                        backgroundColor: Colors.red.shade50,
                        foregroundColor: Colors.red.shade900,
                      ),
                      onPressed: _busy
                          ? null
                          : () => _confirmAndUpdateStatus(
                              device: device,
                              targetStatus: DeviceClaimStatus.revoked,
                              actionLabel: 'Revoke',
                              warningText:
                                  'Permanently revoke ${device.deviceId} and its claim credential? This cannot be undone.',
                            ),
                      icon: const Icon(Icons.gpp_bad_outlined),
                      label: const Text('Revoke Device & Credential'),
                    ),
                  ],
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _RowItem extends StatelessWidget {
  const _RowItem(this.label, this.value);

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 132,
            child: Text(
              label,
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: Colors.grey.shade700),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: Theme.of(
                context,
              ).textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w500),
            ),
          ),
        ],
      ),
    );
  }
}
