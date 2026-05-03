class SlotData {
  const SlotData({
    required this.label,
    required this.watts,
    required this.vrms,
    required this.irms,
    required this.kwh,
    required this.timestamp,
  });

  final String label;
  final double watts;
  final double vrms;
  final double irms;
  final double kwh;
  final int timestamp;

  double get powerFactor => irms == 0 ? 0 : watts / (vrms * irms);

  factory SlotData.fromMap(Map<dynamic, dynamic>? map) {
    if (map == null) return const SlotData(label: '-', watts: 0, vrms: 0, irms: 0, kwh: 0, timestamp: 0);
    return SlotData(
      label: (map['label'] ?? '-') as String,
      watts: ((map['watts'] ?? 0) as num).toDouble(),
      vrms: ((map['vrms'] ?? 0) as num).toDouble(),
      irms: ((map['irms'] ?? 0) as num).toDouble(),
      kwh: ((map['kwh'] ?? 0) as num).toDouble(),
      timestamp: ((map['timestamp'] ?? 0) as num).toInt(),
    );
  }
}

class NodeModel {
  const NodeModel({
    required this.id,
    required this.type,
    required this.label,
    required this.slot1,
    required this.slot2,
    required this.slot3,
    required this.watts,
    required this.kwh,
    required this.relay,
    required this.relayCmd,
  });

  final String id;
  final String type;
  final String label;
  final SlotData? slot1;
  final SlotData? slot2;
  final SlotData? slot3;
  final double watts;
  final double kwh;
  final bool relay;
  final bool relayCmd;

  bool get isOutlet => type == 'outlet';
  bool get isSwitch => type == 'switch';
  List<SlotData> get slots => [slot1, slot2, slot3].nonNulls.toList();
  double get totalKwh => isOutlet ? slots.fold(0, (a, b) => a + b.kwh) : kwh;
  double get currentWatts => isOutlet ? slots.fold(0, (a, b) => a + b.watts) : watts;

  factory NodeModel.fromMap(String id, Map<dynamic, dynamic> map) {
    return NodeModel(
      id: id,
      type: (map['type'] ?? 'outlet') as String,
      label: (map['label'] ?? id) as String,
      slot1: map.containsKey('slot1') ? SlotData.fromMap((map['slot1'] as Map?)?.cast<dynamic, dynamic>()) : null,
      slot2: map.containsKey('slot2') ? SlotData.fromMap((map['slot2'] as Map?)?.cast<dynamic, dynamic>()) : null,
      slot3: map.containsKey('slot3') ? SlotData.fromMap((map['slot3'] as Map?)?.cast<dynamic, dynamic>()) : null,
      watts: ((map['watts'] ?? 0) as num).toDouble(),
      kwh: ((map['kwh'] ?? 0) as num).toDouble(),
      relay: (map['relay'] ?? false) as bool,
      relayCmd: (map['relay_cmd'] ?? false) as bool,
    );
  }
}
