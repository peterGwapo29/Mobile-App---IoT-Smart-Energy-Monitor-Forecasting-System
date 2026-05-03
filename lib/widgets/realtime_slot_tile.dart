import 'package:flutter/material.dart';

import '../models/realtime_monitoring_model.dart';

class RealtimeSlotTile extends StatelessWidget {
  const RealtimeSlotTile({super.key, required this.slot, required this.lineVoltage});

  final RealtimeSlot slot;
  final double lineVoltage;

  @override
  Widget build(BuildContext context) {
    final idle = slot.status.toLowerCase() == 'idle';
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(slot.name),
      subtitle: Text(
        '${lineVoltage.toStringAsFixed(1)}V · ${slot.current.toStringAsFixed(2)}A · ${slot.powerWatts.toStringAsFixed(1)}W',
      ),
      trailing: Chip(
        label: Text(slot.status),
        visualDensity: VisualDensity.compact,
        backgroundColor: idle ? Colors.grey.shade300 : Colors.green.shade100,
      ),
    );
  }
}
