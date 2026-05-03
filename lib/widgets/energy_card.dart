import 'package:flutter/material.dart';

class EnergyCard extends StatelessWidget {
  const EnergyCard({super.key, required this.kwh, required this.costPhp});
  final double kwh;
  final double costPhp;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        gradient: const LinearGradient(colors: [Color(0xFF0F6E56), Color(0xFF1D9E75)]),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text("Today's usage", style: Theme.of(context).textTheme.labelLarge?.copyWith(color: Colors.white70)),
          const SizedBox(height: 8),
          Text('${kwh.toStringAsFixed(2)} kWh',
              style: Theme.of(context).textTheme.headlineMedium?.copyWith(color: Colors.white, fontWeight: FontWeight.w600)),
          const SizedBox(height: 6),
          Text('Estimated cost: ₱${costPhp.toStringAsFixed(2)}',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: Colors.white)),
        ],
      ),
    );
  }
}
