import 'package:flutter/material.dart';

import '../models/gang_model.dart';
import '../models/physical_device_model.dart';
import '../models/relay_command_model.dart';
import '../services/device_capability_resolver.dart';

/// Displays a single physical gang row with household-facing name, trusted
/// physical gang indicator, sensor UID, monitoring summary, and capability-gated
/// ON/OFF toggle.
class GangControlTile extends StatelessWidget {
  const GangControlTile({
    super.key,
    required this.gang,
    required this.snapshot,
    this.deviceType = ScaleDeviceType.switchDevice,
    this.onToggle,
    this.onRetry,
  });

  final ResolvedGang gang;
  final GangControlSnapshot snapshot;
  final ScaleDeviceType deviceType;
  final ValueChanged<bool>? onToggle;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final canControlRelay = DeviceCapabilityResolver.supportsRelayControl(
      deviceType,
      gangHasRelay: gang.spec.hasRelay,
    );
    final hasMonitoring = DeviceCapabilityResolver.supportsEnergyMonitoring(
      deviceType,
      gangHasMonitoring: gang.spec.hasMonitoring,
    );
    final sensorUid = gang.spec.monitoringSerialNumber?.trim();
    final telemetry = gang.telemetry;
    final (Color pillBg, Color pillFg) = switch (snapshot.displayState) {
      RelayDisplayState.on => (Colors.teal.shade50, Colors.teal.shade800),
      RelayDisplayState.off => (Colors.grey.shade200, Colors.grey.shade800),
      RelayDisplayState.unknown => (
        Colors.blueGrey.shade50,
        Colors.blueGrey.shade700,
      ),
      RelayDisplayState.pending => (
        Colors.amber.shade50,
        Colors.amber.shade900,
      ),
      RelayDisplayState.error => (Colors.red.shade50, Colors.red.shade900),
    };

    final monitoringCaption = telemetry != null
        ? '${telemetry.powerWatts.toStringAsFixed(1)} W · ${telemetry.energyKwh.toStringAsFixed(2)} kWh'
        : (hasMonitoring ? 'Energy Monitoring: Enabled' : null);
    final sensorCaption = <String>[
      if (sensorUid != null && sensorUid.isNotEmpty) 'Sensor UID: $sensorUid',
      ?monitoringCaption,
    ].join(' · ');

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      gang.displayName,
                      style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: colorScheme.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        'Gang ${gang.spec.gangNumber}',
                        style: Theme.of(context).textTheme.labelSmall,
                      ),
                    ),
                    if (canControlRelay)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: pillBg,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (snapshot.isInFlight) ...[
                              SizedBox(
                                width: 10,
                                height: 10,
                                child: CircularProgressIndicator(
                                  strokeWidth: 1.8,
                                  color: pillFg,
                                ),
                              ),
                              const SizedBox(width: 4),
                            ],
                            Text(
                              snapshot.isQueuedOffline
                                  ? 'QUEUED'
                                  : snapshot.displayState.badgeLabel,
                              style: Theme.of(context).textTheme.labelSmall
                                  ?.copyWith(
                                    color: pillFg,
                                    fontWeight: FontWeight.w700,
                                  ),
                            ),
                          ],
                        ),
                      ),
                    if (snapshot.isLegacyRoute && canControlRelay)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.indigo.shade50,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          'Legacy',
                          style: Theme.of(context).textTheme.labelSmall
                              ?.copyWith(color: Colors.indigo.shade800),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 3),
                if (!canControlRelay)
                  Text(
                    'Monitoring only (no relay)',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Colors.grey.shade700,
                    ),
                  )
                else ...[
                  Text(
                    snapshot.stateCaption,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: snapshot.displayState == RelayDisplayState.error
                          ? Colors.red.shade800
                          : Colors.grey.shade700,
                    ),
                  ),
                  if (snapshot.displayState == RelayDisplayState.error &&
                      onRetry != null)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: onRetry,
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                          visualDensity: VisualDensity.compact,
                        ),
                        icon: const Icon(Icons.refresh, size: 16),
                        label: const Text('Retry'),
                      ),
                    ),
                ],
                if (sensorCaption.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    sensorCaption,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Colors.teal.shade800,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (canControlRelay)
            Switch(
              key: ValueKey('gang_switch_${snapshot.deviceId}_${gang.gangId}'),
              value: snapshot.effectiveToggleValue,
              onChanged: snapshot.isInFlight ? null : onToggle,
            )
          else
            Icon(Icons.sensors, size: 20, color: Colors.teal.shade700),
        ],
      ),
    );
  }
}
