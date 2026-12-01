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
      powerWatts: ((map['power_watts'] ?? map['powerWatts'] ?? map['power'] ?? 0) as num).toDouble(),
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
    // Direct slot layout from ESP32: slot1, slot2, etc.
    if (slots.isEmpty) {
      final keys = map.keys.map((k) => k.toString()).where((k) => k.startsWith('slot')).toList()..sort();
      for (final k in keys) {
        final v = map[k];
        if (v is Map) {
          slots.add(RealtimeSlot.fromMap(k, v.cast<dynamic, dynamic>()));
        }
      }
    }
    // Flat layout from ESP32 `sensor_data`: current_1, power_1, energy_1, bill_*, etc.
    if (slots.isEmpty &&
        (map['current_1'] != null ||
            map['current_2'] != null ||
            map['power_1'] != null ||
            map['power_2'] != null)) {
      slots.add(
        RealtimeSlot.fromMap(
          'slot1',
          <dynamic, dynamic>{
            'name': 'Slot 1',
            'current': map['current_1'] ?? 0,
            'power_watts': map['power_1'] ?? 0,
          },
        ),
      );
      slots.add(
        RealtimeSlot.fromMap(
          'slot2',
          <dynamic, dynamic>{
            'name': 'Slot 2',
            'current': map['current_2'] ?? 0,
            'power_watts': map['power_2'] ?? 0,
          },
        ),
      );
    }
    double? readOptNum(String camel, String snake) {
      final v = map[camel] ?? map[snake];
      if (v == null) return null;
      if (v is num) return v.toDouble();
      return double.tryParse(v.toString());
    }

    double? readKeyFromMap(Map m, String key) {
      final v = m[key];
      if (v == null) return null;
      if (v is num) return v.toDouble();
      return double.tryParse(v.toString());
    }
    
    double? readKey(String key) => readKeyFromMap(map, key);

    var todayKwh = readOptNum('todayKwh', 'today_kwh');
    var todayCostPhp = readOptNum('todayCostPhp', 'today_cost_php');
    todayKwh ??= readKey('energy_total');
    todayCostPhp ??= readKey('bill_total');

    double voltage = ((map['voltage'] ?? 0) as num).toDouble();
    if (map['summary'] is Map) {
      final summary = map['summary'] as Map;
      todayKwh ??= readKeyFromMap(summary, 'energy_total');
      todayCostPhp ??= readKeyFromMap(summary, 'bill_total');
      voltage = readKeyFromMap(summary, 'voltage') ?? voltage;
    }

    return RealtimeMonitoring(
      voltage: voltage,
      slots: slots,
      todayKwh: todayKwh,
      todayCostPhp: todayCostPhp,
      monthKwh: readOptNum('monthKwh', 'month_kwh'),
      monthCostPhp: readOptNum('monthCostPhp', 'month_cost_php'),
    );
  }
}
