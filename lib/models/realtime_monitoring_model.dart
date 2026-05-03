import '../constants/billing.dart';

class RealtimeSlot {
  const RealtimeSlot({
    required this.slotId,
    required this.name,
    required this.current,
    required this.powerWatts,
    required this.status,
    required this.statusFromDevice,
  });

  final String slotId;
  final String name;
  final double current;
  final double powerWatts;
  /// Normalized status from Firebase, or derived from [current].
  final String status;
  final bool statusFromDevice;

  static String deriveStatus(double currentAmps) {
    return currentAmps < kIdleCurrentThresholdAmps ? 'Idle' : 'Running';
  }

  factory RealtimeSlot.fromMap(String slotId, Map<dynamic, dynamic> map) {
    final current = ((map['current'] ?? 0) as num).toDouble();
    final rawStatus = map['status']?.toString().trim();
    final hasStatus = rawStatus != null && rawStatus.isNotEmpty;
    final normalized = hasStatus ? rawStatus : deriveStatus(current);
    return RealtimeSlot(
      slotId: slotId,
      name: (map['name'] ?? map['label'] ?? slotId) as String,
      current: current,
      powerWatts: ((map['power_watts'] ?? map['powerWatts'] ?? 0) as num).toDouble(),
      status: normalized,
      statusFromDevice: hasStatus,
    );
  }
}

class RealtimeMonitoring {
  const RealtimeMonitoring({
    required this.voltage,
    required this.slots,
    required this.todayKwh,
    required this.todayCostPhp,
    required this.monthKwh,
    required this.monthCostPhp,
  });

  final double voltage;
  final List<RealtimeSlot> slots;
  final double? todayKwh;
  final double? todayCostPhp;
  final double? monthKwh;
  final double? monthCostPhp;

  double get totalPowerWatts => slots.fold(0.0, (a, b) => a + b.powerWatts);

  factory RealtimeMonitoring.fromMap(Map<dynamic, dynamic>? map) {
    if (map == null || map.isEmpty) {
      return const RealtimeMonitoring(
        voltage: 0,
        slots: [],
        todayKwh: null,
        todayCostPhp: null,
        monthKwh: null,
        monthCostPhp: null,
      );
    }
    final slotsRaw = map['slots'];
    final List<RealtimeSlot> slots = <RealtimeSlot>[];
    if (slotsRaw is Map) {
      final keys = slotsRaw.keys.map((k) => k.toString()).toList()..sort();
      for (final k in keys) {
        final v = slotsRaw[k];
        if (v is Map) {
          slots.add(RealtimeSlot.fromMap(k, v.cast<dynamic, dynamic>()));
        }
      }
    }
    double? readOptNum(String camel, String snake) {
      final v = map[camel] ?? map[snake];
      if (v == null) return null;
      if (v is num) return v.toDouble();
      return double.tryParse(v.toString());
    }

    return RealtimeMonitoring(
      voltage: ((map['voltage'] ?? 0) as num).toDouble(),
      slots: slots,
      todayKwh: readOptNum('todayKwh', 'today_kwh'),
      todayCostPhp: readOptNum('todayCostPhp', 'today_cost_php'),
      monthKwh: readOptNum('monthKwh', 'month_kwh'),
      monthCostPhp: readOptNum('monthCostPhp', 'month_cost_php'),
    );
  }
}
