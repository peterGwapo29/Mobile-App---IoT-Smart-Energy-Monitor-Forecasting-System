import 'package:flutter/material.dart';

import '../models/node_model.dart';

class SlotTile extends StatelessWidget {
  const SlotTile({super.key, required this.slot});
  final SlotData slot;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(slot.label),
      subtitle: Text('${slot.vrms.toStringAsFixed(1)}V · ${slot.irms.toStringAsFixed(2)}A · PF ${slot.powerFactor.toStringAsFixed(2)}'),
      trailing: Text('${slot.watts.toStringAsFixed(1)}W'),
    );
  }
}
