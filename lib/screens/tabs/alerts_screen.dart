import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../../models/household_model.dart';
import '../../providers/household_provider.dart';

class AlertsScreen extends StatelessWidget {
  const AlertsScreen({super.key});

  Color _severityColor(String severity) {
    switch (severity) {
      case 'critical':
        return Colors.red;
      case 'warning':
        return Colors.amber.shade700;
      default:
        return Colors.green;
    }
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<HouseholdProvider>();
    return Scaffold(
      appBar: AppBar(title: const Text('Alerts')),
      body: StreamBuilder<List<AlertModel>>(
        stream: provider.alertsStream(),
        builder: (context, snap) {
          if (!snap.hasData) return const Center(child: CircularProgressIndicator());
          final alerts = snap.data!;
          if (alerts.isEmpty) return const Center(child: Text('No alerts'));
          return ListView.builder(
            padding: const EdgeInsets.all(16),
            itemCount: alerts.length,
            itemBuilder: (_, i) {
              final a = alerts[i];
              return Card(
                child: ListTile(
                  leading: CircleAvatar(backgroundColor: _severityColor(a.severity)),
                  title: Text(a.title),
                  subtitle: Text('${a.message}\n${DateFormat.yMd().add_jm().format(DateTime.fromMillisecondsSinceEpoch(a.timestamp))}'),
                ),
              );
            },
          );
        },
      ),
    );
  }
}
