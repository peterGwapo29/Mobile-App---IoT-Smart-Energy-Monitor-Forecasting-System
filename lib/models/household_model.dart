import '../constants/billing.dart';
import 'node_model.dart';

class DailyTotal {
  const DailyTotal({required this.date, required this.kwh, required this.costPhp});
  final String date;
  final double kwh;
  final double costPhp;
}

class AlertModel {
  const AlertModel({
    required this.title,
    required this.message,
    required this.severity,
    required this.timestamp,
  });

  final String title;
  final String message;
  final String severity;
  final int timestamp;

  factory AlertModel.fromMap(Map<dynamic, dynamic> map) {
    return AlertModel(
      title: (map['title'] ?? 'Alert') as String,
      message: (map['message'] ?? '') as String,
      severity: (map['severity'] ?? 'info') as String,
      timestamp: ((map['timestamp'] ?? 0) as num).toInt(),
    );
  }
}

class HouseholdModel {
  const HouseholdModel({
    required this.houseId,
    required this.name,
    required this.location,
    required this.nodes,
  });

  final String houseId;
  final String name;
  final String location;
  final List<NodeModel> nodes;

  double get totalKwh => nodes.fold(0, (a, b) => a + b.totalKwh);
  double get costPhp => totalKwh * kElectricityRatePhpPerKwh;
}
