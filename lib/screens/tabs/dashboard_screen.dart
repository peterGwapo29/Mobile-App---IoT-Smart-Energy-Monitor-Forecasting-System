import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../providers/household_provider.dart';
import '../../widgets/energy_card.dart';
import '../../widgets/realtime_slot_tile.dart';

class DashboardScreen extends StatelessWidget {
  const DashboardScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Consumer<HouseholdProvider>(
      builder: (context, p, _) {
        final hasLegacy = p.nodes.isNotEmpty;
        final hasLive = p.hasRealtimeLayout;
        return Scaffold(
          appBar: AppBar(title: const Text('Home Energy')),
          body: !hasLive && !hasLegacy
              ? const Center(child: Text('No live data yet. ESP32 should write to households/[UID]/realtime_monitoring/'))
              : ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    EnergyCard(kwh: p.todayKwhDisplay, costPhp: p.todayCostDisplay),
                    const SizedBox(height: 16),
                    const Text('7-day mini trend'),
                    const SizedBox(height: 8),
                    SizedBox(
                      height: 120,
                      child: BarChart(
                        BarChartData(
                          borderData: FlBorderData(show: false),
                          gridData: const FlGridData(show: false),
                          titlesData: const FlTitlesData(show: false),
                          barGroups: List.generate(7, (i) {
                            final base = p.todayKwhDisplay <= 0 ? 1.0 : p.todayKwhDisplay;
                            final v = p.forecast.isNotEmpty ? p.forecast[i] : (base * (0.8 + i * 0.05));
                            return BarChartGroupData(x: i, barRods: [BarChartRodData(toY: v, width: 10, color: const Color(0xFF1D9E75))]);
                          }),
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    if (hasLive) ...[
                      Text('Live monitoring (${p.realtimeMonitoring.voltage.toStringAsFixed(1)} V)', style: Theme.of(context).textTheme.titleMedium),
                      const SizedBox(height: 8),
                      Card(
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Column(
                            children: p.realtimeMonitoring.slots
                                .map((s) => RealtimeSlotTile(slot: s, lineVoltage: p.realtimeMonitoring.voltage))
                                .toList(),
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                    ],
                    if (hasLegacy) ...[
                      const Text('Active nodes'),
                      const SizedBox(height: 8),
                      ...p.nodes.map((n) {
                        final ratio = (n.currentWatts / 2000).clamp(0.0, 1.0);
                        return Card(
                          child: ListTile(
                            title: Text(n.label),
                            subtitle: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('${n.currentWatts.toStringAsFixed(1)}W · ${n.totalKwh.toStringAsFixed(3)}kWh'),
                                const SizedBox(height: 6),
                                LinearProgressIndicator(value: ratio),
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
