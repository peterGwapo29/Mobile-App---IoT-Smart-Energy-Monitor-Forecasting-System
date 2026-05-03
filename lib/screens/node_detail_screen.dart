import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../constants/billing.dart';
import '../models/node_model.dart';
import '../providers/household_provider.dart';

class NodeDetailScreen extends StatelessWidget {
  const NodeDetailScreen({super.key, required this.nodeId});

  final String nodeId;

  @override
  Widget build(BuildContext context) {
    return Consumer<HouseholdProvider>(
      builder: (context, provider, _) {
        NodeModel? node;
        for (final candidate in provider.nodes) {
          if (candidate.id == nodeId) {
            node = candidate;
            break;
          }
        }
        if (node == null) {
          return Scaffold(
            appBar: AppBar(title: const Text('Node Details')),
            body: const Center(child: Text('Node not found')),
          );
        }
        final liveNode = node;
        return Scaffold(
          appBar: AppBar(
            title: Text(liveNode.label),
          ),
          body: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Text('Node ID: ${liveNode.id}', style: Theme.of(context).textTheme.labelLarge),
              const SizedBox(height: 8),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Live Summary', style: Theme.of(context).textTheme.titleMedium),
                      const SizedBox(height: 8),
                      Text('Type: ${liveNode.type}'),
                      Text('Watts: ${liveNode.currentWatts.toStringAsFixed(2)} W'),
                      Text('kWh: ${liveNode.totalKwh.toStringAsFixed(4)} kWh'),
                      Text('Estimated cost: ₱${(liveNode.totalKwh * kElectricityRatePhpPerKwh).toStringAsFixed(2)}'),
                      if (liveNode.isSwitch) ...[
                        const SizedBox(height: 8),
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text('Relay command'),
                          subtitle: const Text('Writes to relay_cmd (ESP32 listens here)'),
                          value: liveNode.relayCmd,
                          onChanged: (v) => provider.toggleRelay(liveNode.id, v),
                        ),
                        Text('ESP32 mirrored relay state: ${liveNode.relay ? "ON" : "OFF"}'),
                      ],
                    ],
                  ),
                ),
              ),
              if (liveNode.isOutlet) ...[
                const SizedBox(height: 12),
                Text('Per-slot diagnostics', style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 8),
                ...liveNode.slots.asMap().entries.map((entry) {
                  final i = entry.key + 1;
                  final s = entry.value;
                  return Card(
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Slot $i • ${s.label}', style: Theme.of(context).textTheme.titleSmall),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 12,
                            runSpacing: 8,
                            children: [
                              _MetricChip(label: 'Vrms', value: '${s.vrms.toStringAsFixed(2)} V'),
                              _MetricChip(label: 'Irms', value: '${s.irms.toStringAsFixed(3)} A'),
                              _MetricChip(label: 'Watts', value: '${s.watts.toStringAsFixed(2)} W'),
                              _MetricChip(label: 'kWh', value: s.kwh.toStringAsFixed(4)),
                              _MetricChip(label: 'PF', value: s.powerFactor.toStringAsFixed(3)),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Text(
                            s.timestamp > 0
                                ? 'Last sensor timestamp: ${DateFormat.yMd().add_jms().format(DateTime.fromMillisecondsSinceEpoch(s.timestamp))}'
                                : 'Last sensor timestamp: not available',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                  );
                }),
              ],
            ],
          ),
        );
      },
    );
  }
}

class _MetricChip extends StatelessWidget {
  const _MetricChip({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Chip(
      label: Text('$label: $value'),
      visualDensity: VisualDensity.compact,
    );
  }
}
