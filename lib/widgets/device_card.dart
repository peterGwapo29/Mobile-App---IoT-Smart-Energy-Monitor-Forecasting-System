import 'package:flutter/material.dart';

import '../models/gang_model.dart';
import '../models/household_device_model.dart';
import '../models/physical_device_model.dart';
import '../providers/device_provider.dart';
import 'gang_control_tile.dart';

/// Displays a registered household device card with trusted hardware metadata,
/// room badge, connectivity indicator, and dynamic gang controls.
class DeviceCard extends StatelessWidget {
  const DeviceCard({
    super.key,
    required this.view,
    required this.provider,
    this.roomName,
    required this.onToggleGang,
    required this.onRetryGang,
    required this.onEdit,
    this.onVoiceCommand,
  });

  final RegisteredDeviceView view;
  final DeviceProvider provider;
  final String? roomName;
  final Future<void> Function(String gangId, bool nextState) onToggleGang;
  final Future<void> Function(String gangId) onRetryGang;
  final VoidCallback onEdit;
  final VoidCallback? onVoiceCommand;

  IconData _deviceIcon() {
    switch (view.deviceType) {
      case ScaleDeviceType.switchDevice:
        return Icons.toggle_on_outlined;
      case ScaleDeviceType.socket:
        return Icons.outlet_outlined;
      case ScaleDeviceType.hybrid:
        return Icons.hub_outlined;
      case ScaleDeviceType.unknown:
        return Icons.devices_other;
    }
  }

  @override
  Widget build(BuildContext context) {
    final physical = view.physical;
    final hasTrustedMetadata = physical != null && physical.hasValidMetadata;

    final List<ResolvedGang> resolvedGangs = hasTrustedMetadata
        ? _orderedResolvedGangs(physical)
        : const <ResolvedGang>[];

    final statusColor = view.runtime == null
        ? Colors.blueGrey.shade100
        : (view.isOnline ? Colors.green.shade100 : Colors.grey.shade200);
    final statusLabel = view.runtime == null
        ? 'No live status'
        : (view.isOnline ? 'Online' : 'Offline');

    return Card(
      key: ValueKey('device_card_${view.deviceId}'),
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                CircleAvatar(
                  backgroundColor: Colors.teal.shade50,
                  foregroundColor: const Color(0xFF1D9E75),
                  child: Icon(_deviceIcon()),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        view.displayName,
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        hasTrustedMetadata
                            ? '${physical.hardwareModel} · ${physical.gangCount}-gang · ${physical.deviceType.displayLabel}'
                            : '${view.deviceId} · Metadata pending',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: Colors.grey.shade700,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          Chip(
                            label: Text(roomName ?? 'Unassigned'),
                            visualDensity: VisualDensity.compact,
                            materialTapTargetSize:
                                MaterialTapTargetSize.shrinkWrap,
                          ),
                          Chip(
                            label: Text(statusLabel),
                            backgroundColor: statusColor,
                            visualDensity: VisualDensity.compact,
                            materialTapTargetSize:
                                MaterialTapTargetSize.shrinkWrap,
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                if (onVoiceCommand != null &&
                    hasTrustedMetadata &&
                    view.isVoiceControlEnabled)
                  IconButton(
                    key: ValueKey('voice_mic_${view.deviceId}'),
                    tooltip: 'Voice command',
                    icon: const Icon(Icons.mic_none_outlined),
                    onPressed: onVoiceCommand,
                  ),
                IconButton(
                  tooltip: 'Edit device',
                  icon: const Icon(Icons.edit_outlined),
                  onPressed: onEdit,
                ),
              ],
            ),
            const Divider(height: 20),
            if (!hasTrustedMetadata)
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.amber.shade50,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.amber.shade300),
                ),
                child: const Row(
                  children: [
                    Icon(Icons.warning_amber_rounded, color: Colors.amber),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Hardware gang metadata is incomplete or unavailable. Relay controls are locked for safety.',
                      ),
                    ),
                  ],
                ),
              )
            else
              for (var i = 0; i < resolvedGangs.length; i++) ...[
                if (i > 0) const Divider(height: 1),
                Builder(
                  builder: (context) {
                    final gang = resolvedGangs[i];
                    final snapshot = provider.gangControlSnapshot(
                      view.deviceId,
                      gang.gangId,
                    );
                    return GangControlTile(
                      gang: gang,
                      snapshot: snapshot,
                      deviceType: physical.deviceType,
                      onToggle: (nextState) =>
                          onToggleGang(gang.gangId, nextState),
                      onRetry: () => onRetryGang(gang.gangId),
                    );
                  },
                ),
              ],
          ],
        ),
      ),
    );
  }

  List<ResolvedGang> _orderedResolvedGangs(PhysicalDevice physical) {
    final list = physical.orderedGangSpecs.map((spec) {
      return ResolvedGang(
        spec: spec,
        config: view.assignment.gangs[spec.gangId],
        runtime: view.runtime?.gangs[spec.gangId],
      );
    }).toList();
    list.sort((a, b) {
      final orderA = a.config?.sortOrder ?? a.spec.gangNumber;
      final orderB = b.config?.sortOrder ?? b.spec.gangNumber;
      final cmp = orderA.compareTo(orderB);
      return cmp != 0 ? cmp : a.spec.gangNumber.compareTo(b.spec.gangNumber);
    });
    return list;
  }
}
