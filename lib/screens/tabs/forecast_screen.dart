import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../../providers/household_provider.dart';
import '../../widgets/forecast_chart.dart';

class ForecastScreen extends StatelessWidget {
  const ForecastScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Consumer<HouseholdProvider>(
      builder: (context, p, _) {
        final labels = List<String>.generate(7, (i) => DateFormat('E').format(DateTime.now().add(Duration(days: i + 1))));
        final base = p.todayKwhDisplay <= 0 ? 1 : p.todayKwhDisplay;
        final desc = p.arimaFromDb.arimaDescription;
        final f30 = p.arimaFromDb.forecast30Kwh;
        return Scaffold(
          appBar: AppBar(
            title: const Text('Forecast'),
            actions: [IconButton(onPressed: p.runForecastAndSave, icon: const Icon(Icons.refresh))],
          ),
          body: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              if (f30 != null || (desc != null && desc.isNotEmpty))
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (f30 != null) Text('30-day forecast: ${f30.toStringAsFixed(1)} kWh', style: Theme.of(context).textTheme.titleMedium),
                        if (f30 != null && desc != null && desc.isNotEmpty) const SizedBox(height: 8),
                        if (desc != null && desc.isNotEmpty) Text(desc),
                      ],
                    ),
                  ),
                ),
              if (f30 != null || (desc != null && desc.isNotEmpty)) const SizedBox(height: 16),
              ForecastChart(values: p.forecast, labels: labels),
              const SizedBox(height: 16),
              const Text('7-day breakdown'),
              const SizedBox(height: 8),
              if (p.forecast.isEmpty)
                const Card(child: Padding(padding: EdgeInsets.all(16), child: Text('No forecast yet. Tap refresh.')))
              else
                ...List.generate(p.forecast.length, (i) {
                  final v = p.forecast[i];
                  final change = ((v - base) / base) * 100;
                  return Card(
                    child: ListTile(
                      title: Text(DateFormat('EEEE').format(DateTime.now().add(Duration(days: i + 1)))),
                      subtitle: Text('${v.toStringAsFixed(2)} kWh'),
                      trailing: Text('${change >= 0 ? '+' : ''}${change.toStringAsFixed(1)}%'),
                    ),
                  );
                }),
            ],
          ),
        );
      },
    );
  }
}
