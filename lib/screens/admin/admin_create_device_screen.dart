import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../models/gang_model.dart';
import '../../models/physical_device_model.dart';
import '../../providers/admin_provisioning_provider.dart';
import '../../services/device_capability_resolver.dart';
import '../../services/device_provisioning_service.dart';
import 'admin_guard.dart';
import 'admin_qr_label_screen.dart';

/// Simplified administrative form to provision a physical ScaleVision Socket or
/// Switch (1–3 gangs), persist it atomically to Firebase RTDB, and issue its
/// single parent claim QR code after persistence verification.
class AdminCreateDeviceScreen extends StatefulWidget {
  const AdminCreateDeviceScreen({super.key});

  @override
  State<AdminCreateDeviceScreen> createState() =>
      _AdminCreateDeviceScreenState();
}

class _AdminCreateDeviceScreenState extends State<AdminCreateDeviceScreen> {
  final _formKey = GlobalKey<FormState>();
  final _titleCtrl = TextEditingController();
  final _serialCtrl = TextEditingController();

  ScaleDeviceType _deviceType = ScaleDeviceType.switchDevice;
  int _gangCount = 1;
  final List<TextEditingController> _sensorUidCtrls = <TextEditingController>[
    TextEditingController(),
  ];

  bool _submitting = false;
  String? _error;

  @override
  void dispose() {
    _titleCtrl.dispose();
    _serialCtrl.dispose();
    for (final ctrl in _sensorUidCtrls) {
      ctrl.dispose();
    }
    super.dispose();
  }

  void _updateGangCount(int nextCount) {
    if (nextCount < 1 || nextCount > 3 || nextCount == _gangCount) return;
    setState(() {
      _gangCount = nextCount;
      while (_sensorUidCtrls.length < nextCount) {
        _sensorUidCtrls.add(TextEditingController());
      }
      while (_sensorUidCtrls.length > nextCount) {
        _sensorUidCtrls.removeLast().dispose();
      }
    });
  }

  String? _validateSensorUid(int gangIndex, String? raw) {
    final trimmed = raw?.trim() ?? '';
    if (trimmed.isEmpty) {
      return 'Gang ${gangIndex + 1} Sensor UID is required.';
    }
    final normalized = DeviceProvisioningService.normalizeSensorUid(trimmed);
    if (normalized.length < 3) {
      return 'Sensor UID must be at least 3 valid characters.';
    }
    final parentNorm = DeviceProvisioningService.normalizeSerial(
      _serialCtrl.text,
    );
    if (parentNorm.isNotEmpty && normalized == parentNorm) {
      return 'Sensor UID must differ from Serial Number / Device UID.';
    }
    for (var i = 0; i < _sensorUidCtrls.length; i++) {
      if (i == gangIndex) continue;
      final otherNorm = DeviceProvisioningService.normalizeSensorUid(
        _sensorUidCtrls[i].text,
      );
      if (otherNorm.isNotEmpty && otherNorm == normalized) {
        return 'Duplicate Sensor UID with Gang ${i + 1}.';
      }
    }
    return null;
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() {
      _submitting = true;
      _error = null;
    });

    final relayEnabled = DeviceCapabilityResolver.supportsRelayControl(
      _deviceType,
    );
    final gangSpecs = <String, GangSpec>{
      for (var i = 0; i < _gangCount; i++)
        'gang_${i + 1}': GangSpec(
          gangId: 'gang_${i + 1}',
          gangNumber: i + 1,
          hasRelay: relayEnabled,
          hasMonitoring: true,
          sensorType: GangSensorType.pzem004t,
          sensorChannel: DeviceProvisioningService.normalizeSensorUid(
            _sensorUidCtrls[i].text,
          ),
          gangName: 'Gang ${i + 1}',
          monitoringModel: 'PZEM-004T',
          monitoringSerialNumber: _sensorUidCtrls[i].text.trim(),
        ),
    };

    try {
      final result = await context
          .read<AdminProvisioningProvider>()
          .provisionDevice(
            inventoryLabel: _titleCtrl.text.trim(),
            deviceType: _deviceType,
            serialNumber: _serialCtrl.text.trim(),
            gangCount: _gangCount,
            gangSpecs: gangSpecs,
            requireSensorUids: true,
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
                  TextFormField(
                    key: const ValueKey('provision_device_title'),
                    controller: _titleCtrl,
                    enabled: !_submitting,
                    textInputAction: TextInputAction.next,
                    decoration: const InputDecoration(
                      labelText: 'Device Title',
                      hintText: 'e.g. ScaleVision Smart Switch - Bedroom',
                      border: OutlineInputBorder(),
                    ),
                    validator: (v) => (v == null || v.trim().isEmpty)
                        ? 'Device title is required.'
                        : null,
                  ),
                  const SizedBox(height: 14),
                  DropdownButtonFormField<ScaleDeviceType>(
                    key: const ValueKey('provision_device_type'),
                    initialValue: _deviceType,
                    decoration: const InputDecoration(
                      labelText: 'Device Type',
                      border: OutlineInputBorder(),
                    ),
                    items: const [
                      DropdownMenuItem(
                        value: ScaleDeviceType.socket,
                        child: Text('Socket'),
                      ),
                      DropdownMenuItem(
                        value: ScaleDeviceType.switchDevice,
                        child: Text('Switch'),
                      ),
                    ],
                    onChanged: _submitting
                        ? null
                        : (v) {
                            if (v != null) setState(() => _deviceType = v);
                          },
                  ),
                  const SizedBox(height: 14),
                  TextFormField(
                    key: const ValueKey('provision_serial_number'),
                    controller: _serialCtrl,
                    enabled: !_submitting,
                    textInputAction: TextInputAction.next,
                    decoration: const InputDecoration(
                      labelText: 'Serial Number / Device UID',
                      hintText: 'e.g. SV-OUT-000001',
                      border: OutlineInputBorder(),
                    ),
                    validator: (v) {
                      final trimmed = v?.trim() ?? '';
                      if (trimmed.isEmpty) {
                        return 'Serial number / Device UID is required.';
                      }
                      if (DeviceProvisioningService.normalizeSerial(
                            trimmed,
                          ).length <
                          3) {
                        return 'Serial number must be at least 3 valid characters.';
                      }
                      return null;
                    },
                  ),
                  const SizedBox(height: 14),
                  DropdownButtonFormField<int>(
                    key: const ValueKey('provision_gang_count'),
                    initialValue: _gangCount,
                    decoration: const InputDecoration(
                      labelText: 'Gang Count',
                      border: OutlineInputBorder(),
                    ),
                    items: const [
                      DropdownMenuItem(value: 1, child: Text('1 Gang')),
                      DropdownMenuItem(value: 2, child: Text('2 Gangs')),
                      DropdownMenuItem(value: 3, child: Text('3 Gangs')),
                    ],
                    onChanged: _submitting
                        ? null
                        : (v) {
                            if (v != null) _updateGangCount(v);
                          },
                  ),
                  const SizedBox(height: 18),
                  Text(
                    'Gang Sensor Identification',
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  const SizedBox(height: 8),
                  for (var i = 0; i < _gangCount; i++)
                    Card(
                      margin: const EdgeInsets.only(bottom: 10),
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Gang ${i + 1}',
                              style: Theme.of(context).textTheme.titleSmall
                                  ?.copyWith(fontWeight: FontWeight.w600),
                            ),
                            const SizedBox(height: 8),
                            TextFormField(
                              key: ValueKey('gang_sensor_uid_${i + 1}'),
                              controller: _sensorUidCtrls[i],
                              enabled: !_submitting,
                              textInputAction: i + 1 < _gangCount
                                  ? TextInputAction.next
                                  : TextInputAction.done,
                              decoration: InputDecoration(
                                labelText: 'Gang ${i + 1} Sensor UID',
                                hintText: 'e.g. PZEM-00${i + 1}',
                                border: const OutlineInputBorder(),
                              ),
                              validator: (v) => _validateSensorUid(i, v),
                            ),
                          ],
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
                    key: const ValueKey('provision_submit_button'),
                    onPressed: _submitting ? null : _submit,
                    icon: _submitting
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.qr_code_2),
                    label: Text(_submitting ? 'Provisioning...' : 'Submit'),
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
