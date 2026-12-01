import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../models/device_capabilities_model.dart';
import '../../models/gang_model.dart';
import '../../models/physical_device_model.dart';
import '../../providers/admin_provisioning_provider.dart';
import '../../services/device_provisioning_service.dart';
import 'admin_guard.dart';
import 'admin_qr_label_screen.dart';

class _GangDraft {
  _GangDraft({
    required this.gangNumber,
    required this.hasRelay,
    required this.hasMonitoring,
    required this.sensorType,
  });

  final int gangNumber;
  bool hasRelay;
  bool hasMonitoring;
  GangSensorType sensorType;
}

/// Administrative form to provision a physical ScaleVision device, generate
/// unique ID + claim credentials, and open the QR preview/export screen.
class AdminCreateDeviceScreen extends StatefulWidget {
  const AdminCreateDeviceScreen({super.key});

  @override
  State<AdminCreateDeviceScreen> createState() =>
      _AdminCreateDeviceScreenState();
}

class _AdminCreateDeviceScreenState extends State<AdminCreateDeviceScreen> {
  final _formKey = GlobalKey<FormState>();
  final _inventoryLabelCtrl = TextEditingController();
  final _modelCtrl = TextEditingController(text: 'ScaleVision-2G');
  final _serialCtrl = TextEditingController();
  final _firmwareCtrl = TextEditingController(text: '1.0.0');
  final _notesCtrl = TextEditingController();

  ScaleDeviceType _deviceType = ScaleDeviceType.switchDevice;
  int _gangCount = 2;

  bool _capRelay = true;
  bool _capMonitoring = false;
  bool _capVoltage = false;
  bool _capCurrent = false;
  bool _capPower = false;
  bool _capEnergy = false;
  bool _capPowerFactor = false;
  bool _capFrequency = false;

  late List<_GangDraft> _gangDrafts;
  bool _submitting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _gangDrafts = _buildGangDrafts(2, hasRelay: true, hasMonitoring: false);
  }

  @override
  void dispose() {
    _inventoryLabelCtrl.dispose();
    _modelCtrl.dispose();
    _serialCtrl.dispose();
    _firmwareCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  List<_GangDraft> _buildGangDrafts(
    int count, {
    required bool hasRelay,
    required bool hasMonitoring,
    GangSensorType sensorType = GangSensorType.none,
  }) {
    return List<_GangDraft>.generate(
      count,
      (i) => _GangDraft(
        gangNumber: i + 1,
        hasRelay: hasRelay,
        hasMonitoring: hasMonitoring,
        sensorType: sensorType,
      ),
    );
  }

  void _applyTwoGangSwitchPreset() {
    setState(() {
      _deviceType = ScaleDeviceType.switchDevice;
      _modelCtrl.text = 'ScaleVision-2G';
      _gangCount = 2;
      _capRelay = true;
      _capMonitoring = false;
      _capVoltage = false;
      _capCurrent = false;
      _capPower = false;
      _capEnergy = false;
      _capPowerFactor = false;
      _capFrequency = false;
      _gangDrafts = _buildGangDrafts(
        2,
        hasRelay: true,
        hasMonitoring: false,
        sensorType: GangSensorType.none,
      );
    });
  }

  void _applyTwoGangMonitorPreset() {
    setState(() {
      _deviceType = ScaleDeviceType.socket;
      _modelCtrl.text = 'ScaleVision-2G-Monitor';
      _gangCount = 2;
      _capRelay = true;
      _capMonitoring = true;
      _capVoltage = true;
      _capCurrent = true;
      _capPower = true;
      _capEnergy = true;
      _capPowerFactor = true;
      _capFrequency = true;
      _gangDrafts = _buildGangDrafts(
        2,
        hasRelay: true,
        hasMonitoring: true,
        sensorType: GangSensorType.pzem004t,
      );
    });
  }

  void _updateGangCount(int nextCount) {
    setState(() {
      _gangCount = nextCount;
      final next = <_GangDraft>[];
      for (var i = 0; i < nextCount; i++) {
        if (i < _gangDrafts.length) {
          next.add(_gangDrafts[i]);
        } else {
          next.add(
            _GangDraft(
              gangNumber: i + 1,
              hasRelay: _capRelay,
              hasMonitoring: _capMonitoring,
              sensorType: _capMonitoring
                  ? GangSensorType.pzem004t
                  : GangSensorType.none,
            ),
          );
        }
      }
      _gangDrafts = next;
    });
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() {
      _submitting = true;
      _error = null;
    });

    final capabilities = DeviceCapabilities(
      relayControl: _capRelay,
      electricityMonitoring: _capMonitoring,
      voltageMonitoring: _capVoltage,
      currentMonitoring: _capCurrent,
      activePowerMonitoring: _capPower,
      energyMonitoring: _capEnergy,
      powerFactorMonitoring: _capPowerFactor,
      frequencyMonitoring: _capFrequency,
    );

    final gangSpecs = <String, GangSpec>{
      for (final d in _gangDrafts)
        'gang_${d.gangNumber}': GangSpec(
          gangId: 'gang_${d.gangNumber}',
          gangNumber: d.gangNumber,
          hasRelay: d.hasRelay,
          hasMonitoring: d.hasMonitoring,
          sensorType: d.hasMonitoring ? d.sensorType : GangSensorType.none,
          sensorChannel: d.hasMonitoring && d.sensorType != GangSensorType.none
              ? '${d.sensorType.wireValue}_${d.gangNumber}'
              : null,
        ),
    };

    try {
      final result = await context
          .read<AdminProvisioningProvider>()
          .provisionDevice(
            inventoryLabel: _inventoryLabelCtrl.text.trim(),
            deviceType: _deviceType,
            hardwareModel: _modelCtrl.text.trim(),
            serialNumber: _serialCtrl.text.trim(),
            gangCount: _gangCount,
            firmwareVersion: _firmwareCtrl.text.trim(),
            hardwareNotes: _notesCtrl.text.trim(),
            capabilities: capabilities,
            gangSpecs: gangSpecs,
          );
      if (!mounted) return;
      await Navigator.of(context).pushReplacement(
        MaterialPageRoute(builder: (_) => AdminQrLabelScreen(result: result)),
      );
    } on DeviceProvisioningException catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = e.message;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = 'Failed to provision device. Please try again.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AdminGuard(
      child: Scaffold(
        appBar: AppBar(title: const Text('Provision Physical Device')),
        body: SafeArea(
          child: Form(
            key: _formKey,
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'Hardware Presets',
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      ActionChip(
                        avatar: const Icon(Icons.toggle_on_outlined, size: 18),
                        label: const Text('2-Gang Smart Switch'),
                        onPressed: _submitting
                            ? null
                            : _applyTwoGangSwitchPreset,
                      ),
                      ActionChip(
                        avatar: const Icon(Icons.outlet_outlined, size: 18),
                        label: const Text('2-Gang PZEM Socket'),
                        onPressed: _submitting
                            ? null
                            : _applyTwoGangMonitorPreset,
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  TextFormField(
                    controller: _inventoryLabelCtrl,
                    enabled: !_submitting,
                    decoration: const InputDecoration(
                      labelText: 'Inventory Label (optional)',
                      hintText: 'e.g. Batch A Unit 01',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<ScaleDeviceType>(
                    initialValue: _deviceType,
                    decoration: const InputDecoration(
                      labelText: 'Device Type',
                      border: OutlineInputBorder(),
                    ),
                    items: const [
                      DropdownMenuItem(
                        value: ScaleDeviceType.switchDevice,
                        child: Text('Smart Switch'),
                      ),
                      DropdownMenuItem(
                        value: ScaleDeviceType.socket,
                        child: Text('Monitoring Socket'),
                      ),
                      DropdownMenuItem(
                        value: ScaleDeviceType.hybrid,
                        child: Text('Hybrid Device'),
                      ),
                    ],
                    onChanged: _submitting
                        ? null
                        : (v) {
                            if (v != null) setState(() => _deviceType = v);
                          },
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _modelCtrl,
                    enabled: !_submitting,
                    decoration: const InputDecoration(
                      labelText: 'Hardware Model',
                      border: OutlineInputBorder(),
                    ),
                    validator: (v) => (v == null || v.trim().isEmpty)
                        ? 'Hardware model is required.'
                        : null,
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _serialCtrl,
                    enabled: !_submitting,
                    decoration: const InputDecoration(
                      labelText: 'Serial Number',
                      hintText: 'e.g. SV-SN-000001',
                      border: OutlineInputBorder(),
                    ),
                    validator: (v) {
                      final trimmed = v?.trim() ?? '';
                      if (trimmed.isEmpty) {
                        return 'Serial number is required.';
                      }
                      if (DeviceProvisioningService.normalizeSerial(
                            trimmed,
                          ).length <
                          3) {
                        return 'Serial number must be at least 3 characters.';
                      }
                      return null;
                    },
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<int>(
                    initialValue: _gangCount,
                    decoration: const InputDecoration(
                      labelText: 'Gang Count',
                      border: OutlineInputBorder(),
                    ),
                    items: List<DropdownMenuItem<int>>.generate(
                      8,
                      (i) => DropdownMenuItem(
                        value: i + 1,
                        child: Text('${i + 1} Gang${i == 0 ? '' : 's'}'),
                      ),
                    ),
                    onChanged: _submitting
                        ? null
                        : (v) {
                            if (v != null) _updateGangCount(v);
                          },
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _firmwareCtrl,
                    enabled: !_submitting,
                    decoration: const InputDecoration(
                      labelText: 'Firmware Version (optional)',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _notesCtrl,
                    enabled: !_submitting,
                    maxLines: 2,
                    decoration: const InputDecoration(
                      labelText: 'Hardware Notes (optional)',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'Device Capabilities',
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Relay Control'),
                    value: _capRelay,
                    onChanged: _submitting
                        ? null
                        : (v) => setState(() => _capRelay = v),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Electricity Monitoring'),
                    value: _capMonitoring,
                    onChanged: _submitting
                        ? null
                        : (v) => setState(() {
                            _capMonitoring = v;
                            if (!v) {
                              _capVoltage = false;
                              _capCurrent = false;
                              _capPower = false;
                              _capEnergy = false;
                              _capPowerFactor = false;
                              _capFrequency = false;
                            }
                          }),
                  ),
                  if (_capMonitoring) ...[
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Voltage'),
                      value: _capVoltage,
                      onChanged: _submitting
                          ? null
                          : (v) => setState(() => _capVoltage = v == true),
                    ),
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Current'),
                      value: _capCurrent,
                      onChanged: _submitting
                          ? null
                          : (v) => setState(() => _capCurrent = v == true),
                    ),
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Active Power'),
                      value: _capPower,
                      onChanged: _submitting
                          ? null
                          : (v) => setState(() => _capPower = v == true),
                    ),
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Active Energy (kWh)'),
                      value: _capEnergy,
                      onChanged: _submitting
                          ? null
                          : (v) => setState(() => _capEnergy = v == true),
                    ),
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Power Factor'),
                      value: _capPowerFactor,
                      onChanged: _submitting
                          ? null
                          : (v) => setState(() => _capPowerFactor = v == true),
                    ),
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Frequency'),
                      value: _capFrequency,
                      onChanged: _submitting
                          ? null
                          : (v) => setState(() => _capFrequency = v == true),
                    ),
                  ],
                  const SizedBox(height: 12),
                  Text(
                    'Physical Gang Specifications',
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  const SizedBox(height: 8),
                  ..._gangDrafts.map(
                    (g) => Card(
                      margin: const EdgeInsets.only(bottom: 10),
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'gang_${g.gangNumber} (Gang ${g.gangNumber})',
                              style: Theme.of(context).textTheme.labelLarge,
                            ),
                            SwitchListTile(
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              title: const Text('Has Relay'),
                              value: g.hasRelay,
                              onChanged: _submitting
                                  ? null
                                  : (v) => setState(() => g.hasRelay = v),
                            ),
                            SwitchListTile(
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              title: const Text('Has Monitoring Sensor'),
                              value: g.hasMonitoring,
                              onChanged: _submitting
                                  ? null
                                  : (v) => setState(() {
                                      g.hasMonitoring = v;
                                      if (v &&
                                          g.sensorType == GangSensorType.none) {
                                        g.sensorType = GangSensorType.pzem004t;
                                      }
                                    }),
                            ),
                            if (g.hasMonitoring)
                              DropdownButtonFormField<GangSensorType>(
                                initialValue: g.sensorType,
                                decoration: const InputDecoration(
                                  labelText: 'Sensor Type',
                                  border: OutlineInputBorder(),
                                  isDense: true,
                                ),
                                items: const [
                                  DropdownMenuItem(
                                    value: GangSensorType.pzem004t,
                                    child: Text('PZEM-004T'),
                                  ),
                                  DropdownMenuItem(
                                    value: GangSensorType.ctClamp,
                                    child: Text('CT Clamp'),
                                  ),
                                  DropdownMenuItem(
                                    value: GangSensorType.none,
                                    child: Text('None'),
                                  ),
                                ],
                                onChanged: _submitting
                                    ? null
                                    : (v) {
                                        if (v != null) {
                                          setState(() => g.sensorType = v);
                                        }
                                      },
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: Colors.red.shade50,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: Colors.red.shade200),
                      ),
                      child: Text(
                        _error!,
                        style: TextStyle(color: Colors.red.shade900),
                      ),
                    ),
                  ],
                  const SizedBox(height: 16),
                  FilledButton.icon(
                    onPressed: _submitting ? null : _submit,
                    icon: _submitting
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.qr_code_2),
                    label: Text(
                      _submitting
                          ? 'Provisioning Device...'
                          : 'Provision & Generate QR',
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
