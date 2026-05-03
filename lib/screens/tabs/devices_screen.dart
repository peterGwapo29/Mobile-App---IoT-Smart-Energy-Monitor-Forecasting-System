import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../providers/household_provider.dart';
import '../node_detail_screen.dart';
import '../../widgets/slot_tile.dart';
import '../../widgets/realtime_slot_tile.dart';

class DevicesScreen extends StatelessWidget {
  const DevicesScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Consumer<HouseholdProvider>(
      builder: (context, p, _) {
        final hasLegacy = p.nodes.isNotEmpty;
        final hasLive = p.hasRealtimeLayout;
        return Scaffold(
          appBar: AppBar(title: const Text('Devices')),
          body: !hasLive && !hasLegacy
              ? const Center(child: Text('No devices yet. Waiting for realtime_monitoring or nodes in RTDB.'))
              : ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    if (hasLive) ...[
                      Text('Realtime slots', style: Theme.of(context).textTheme.titleMedium),
                      const SizedBox(height: 8),
                      Card(
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('Shared line voltage: ${p.realtimeMonitoring.voltage.toStringAsFixed(1)} V'),
                              const SizedBox(height: 8),
                              ...p.realtimeMonitoring.slots.map(
                                (s) => RealtimeSlotTile(slot: s, lineVoltage: p.realtimeMonitoring.voltage),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                    ],
                    Text('Outlet Nodes', style: Theme.of(context).textTheme.titleMedium),
                    const SizedBox(height: 8),
                    if (p.outletNodes.isEmpty)
                      const Padding(
                        padding: EdgeInsets.only(bottom: 8),
                        child: Text('No outlet nodes under households/[UID]/nodes/', style: TextStyle(color: Colors.grey)),
                      )
                    else
                      ...p.outletNodes.map((n) => Card(
                          child: InkWell(
                            onTap: () {
                              Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (_) => NodeDetailScreen(nodeId: n.id),
                                ),
                              );
                            },
                            child: Padding(
                              padding: const EdgeInsets.all(12),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          n.label,
                                          style: Theme.of(context).textTheme.titleMedium,
                                        ),
                                      ),
                                      const Icon(Icons.chevron_right),
                                    ],
                                  ),
                                  const SizedBox(height: 8),
                                  ...n.slots.map((s) => SlotTile(slot: s)),
                                ],
                              ),
                            ),
                          ),
                        )),
                    const SizedBox(height: 12),
                    Text('Switch Nodes', style: Theme.of(context).textTheme.titleMedium),
                    const SizedBox(height: 8),
                    if (p.switchNodes.isEmpty)
                      const Text('No switch nodes under households/[UID]/nodes/', style: TextStyle(color: Colors.grey))
                    else
                      ...p.switchNodes.map((n) => Card(
                          child: ListTile(
                            onTap: () {
                              Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (_) => NodeDetailScreen(nodeId: n.id),
                                ),
                              );
                            },
                            title: Text(n.label),
                            subtitle: Text('${n.watts.toStringAsFixed(1)}W · ${n.kwh.toStringAsFixed(3)}kWh'),
                            trailing: Switch(
                              value: n.relayCmd,
                              onChanged: (v) => p.toggleRelay(n.id, v),
                            ),
                          ),
                        )),
                  ],
                ),
        );
      },
    );
  }
}
