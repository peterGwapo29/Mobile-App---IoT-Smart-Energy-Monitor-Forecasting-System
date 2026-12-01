class DeviceCapabilities {
  const DeviceCapabilities({
    this.relayControl = false,
    this.electricityMonitoring = false,
    this.voltageMonitoring = false,
    this.currentMonitoring = false,
    this.activePowerMonitoring = false,
    this.energyMonitoring = false,
    this.powerFactorMonitoring = false,
    this.frequencyMonitoring = false,
  });

  final bool relayControl;
  final bool electricityMonitoring;
  final bool voltageMonitoring;
  final bool currentMonitoring;
  final bool activePowerMonitoring;
  final bool energyMonitoring;
  final bool powerFactorMonitoring;
  final bool frequencyMonitoring;

  bool get hasAnyMonitoring =>
      electricityMonitoring ||
      voltageMonitoring ||
      currentMonitoring ||
      activePowerMonitoring ||
      energyMonitoring ||
      powerFactorMonitoring ||
      frequencyMonitoring;

  factory DeviceCapabilities.fromMap(Map<dynamic, dynamic>? map) {
    if (map == null) return const DeviceCapabilities();
    return DeviceCapabilities(
      relayControl: _readBool(map['relayControl']),
      electricityMonitoring: _readBool(map['electricityMonitoring']),
      voltageMonitoring: _readBool(map['voltageMonitoring']),
      currentMonitoring: _readBool(map['currentMonitoring']),
      activePowerMonitoring: _readBool(map['activePowerMonitoring']),
      energyMonitoring: _readBool(map['energyMonitoring']),
      powerFactorMonitoring: _readBool(map['powerFactorMonitoring']),
      frequencyMonitoring: _readBool(map['frequencyMonitoring']),
    );
  }

  Map<String, dynamic> toMap() => <String, dynamic>{
        'relayControl': relayControl,
        'electricityMonitoring': electricityMonitoring,
        'voltageMonitoring': voltageMonitoring,
        'currentMonitoring': currentMonitoring,
        'activePowerMonitoring': activePowerMonitoring,
        'energyMonitoring': energyMonitoring,
        'powerFactorMonitoring': powerFactorMonitoring,
        'frequencyMonitoring': frequencyMonitoring,
      };

  static bool _readBool(dynamic value) => value == true;
}
