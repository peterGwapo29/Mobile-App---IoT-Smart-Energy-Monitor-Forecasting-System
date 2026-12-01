import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../models/gang_model.dart';
import '../../models/physical_device_model.dart';
import '../../providers/admin_provisioning_provider.dart';
import '../../services/device_capability_resolver.dart';
import '../../services/device_provisioning_service.dart';
import 'admin_guard.dart';

/// Simplified mobile form for editing a provisioned device's title, type,
/// parent serial/UID, gang count (1–3), and gang Sensor UIDs while preserving
/// `deviceId`, `claimStatus`, `ownerHouseId`, and the existing QR credential.
class AdminEditDeviceScreen extends StatefulWidget {
  const AdminEditDeviceScreen({super.key, required this.deviceId});

  final String deviceId;

  @override
  State<AdminEditDeviceScreen> createState() => _AdminEditDeviceScreenState();
}

class _AdminEditDeviceScreenState extends State<AdminEditDeviceScreen> {
  final _formKey = GlobalKey<FormState>();
  final _titleCtrl = TextEditingController();
  final _serialCtrl = TextEditingController();

  PhysicalDevice? _initialDevice;
  ScaleDeviceType _deviceType = ScaleDeviceType.switchDevice;
  int _gangCount = 1;
  final List<TextEditingController> _sensorUidCtrls = <TextEditingController>[];

  bool _initialized = false;
  bool _submitting = false;
  String? _error;

  void _hydrateFromDevice(PhysicalDevice device) {
    if (_initialized) return;
    _initialized = true;
    _initialDevice = device;
    _titleCtrl.text = (device.inventoryLabel ?? '').trim().isNotEmpty
        ? device.inventoryLabel!.trim()
        : device.hardwareModel;
    _serialCtrl.text = device.serialNumber;
    _deviceType = device.deviceType == ScaleDeviceType.unknown
        ? ScaleDeviceType.switchDevice
        : device.deviceType;
    _gangCount = device.gangCount.clamp(1, 3);

    final ordered = device.orderedGangSpecs;
    for (var i = 0; i < _gangCount; i++) {
      final spec = i < ordered.length ? ordered[i] : null;
      _sensorUidCtrls.add(
        TextEditingController(text: spec?.monitoringSerialNumber ?? ''),
      );
    }
  }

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

  Future<void> _save(PhysicalDevice existing) async {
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
      await context.read<AdminProvisioningProvider>().editDevice(
        existing: existing,
        inventoryLabel: _titleCtrl.text.trim(),
        deviceType: _deviceType,
        serialNumber: _serialCtrl.text.trim(),
        gangCount: _gangCount,
        gangSpecs: gangSpecs,
        requireSensorUids: true,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Device updated cleanly. Existing QR claim credential preserved.',
          ),
        ),
      );
      Navigator.of(context).pop(true);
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
        _error = 'Failed to update device metadata.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AdminGuard(
      child: Consumer<AdminProvisioningProvider>(
        builder: (context, provider, _) {
          final device = provider.findById(widget.deviceId) ?? _initialDevice;
          if (device == null) {
            return Scaffold(
              appBar: AppBar(title: const Text('Edit Device')),
              body: const Center(child: Text('Device not found in inventory.')),
            );
          }

          _hydrateFromDevice(device);
          final isClaimed = device.claimStatus == DeviceClaimStatus.claimed;
          final isRevoked = device.claimStatus == DeviceClaimStatus.revoked;

          return Scaffold(
            appBar: AppBar(title: Text('Edit ${device.deviceId}')),
            body: SafeArea(
              child: Form(
                key: _formKey,
                child: ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        Chip(label: Text('ID: ${device.deviceId}')),
                        Chip(
                          label: Text(
                            'Status: ${device.claimStatus.displayLabel}',
                          ),
                        ),
                        Chip(
                          label: Text(
                            device.ownerHouseId != null
                                ? 'Household: ${device.ownerHouseId}'
                                : 'Unclaimed',
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    if (isClaimed)
                      Container(
                        margin: const EdgeInsets.only(bottom: 14),
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: Colors.blue.shade50,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: Colors.blue.shade200),
                        ),
                        child: const Text(
                          'This device is claimed by a household. Protected hardware fields (device type, serial number, and gang count) are locked; Device Title and gang Sensor UIDs remain editable.',
                        ),
                      ),
                    if (isRevoked)
                      Container(
                        margin: const EdgeInsets.only(bottom: 14),
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: Colors.red.shade50,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: Colors.red.shade200),
                        ),
                        child: const Text('Revoked devices cannot be edited.'),
                      ),
                    TextFormField(
                      key: const ValueKey('edit_device_title'),
                      controller: _titleCtrl,
                      enabled: !_submitting && !isRevoked,
                      decoration: const InputDecoration(
                        labelText: 'Device Title',
                        border: OutlineInputBorder(),
                      ),
                      validator: (v) => (v == null || v.trim().isEmpty)
                          ? 'Device title is required.'
                          : null,
                    ),
                    const SizedBox(height: 14),
                    DropdownButtonFormField<ScaleDeviceType>(
                      key: const ValueKey('edit_device_type'),
                      initialValue: _deviceType,
                      decoration: const InputDecoration(
                        labelText: 'Device Type',
                        border: OutlineInputBorder(),
                      ),
                      items: [
                        const DropdownMenuItem(
                          value: ScaleDeviceType.socket,
                          child: Text('Socket'),
                        ),
                        const DropdownMenuItem(
                          value: ScaleDeviceType.switchDevice,
                          child: Text('Switch'),
                        ),
                        if (_deviceType == ScaleDeviceType.hybrid)
                          const DropdownMenuItem(
                            value: ScaleDeviceType.hybrid,
                            child: Text('Hybrid (Legacy)'),
                          ),
                      ],
                      onChanged: (_submitting || isClaimed || isRevoked)
                          ? null
                          : (v) {
                              if (v != null) setState(() => _deviceType = v);
                            },
                    ),
                    const SizedBox(height: 14),
                    TextFormField(
                      key: const ValueKey('edit_serial_number'),
                      controller: _serialCtrl,
                      enabled: !_submitting && !isClaimed && !isRevoked,
                      decoration: const InputDecoration(
                        labelText: 'Serial Number / Device UID',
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
                      key: const ValueKey('edit_gang_count'),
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
                      onChanged: (_submitting || isClaimed || isRevoked)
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
                                key: ValueKey('edit_gang_sensor_uid_${i + 1}'),
                                controller: _sensorUidCtrls[i],
                                enabled: !_submitting && !isRevoked,
                                decoration: InputDecoration(
                                  labelText: 'Gang ${i + 1} Sensor UID',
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
                      key: const ValueKey('edit_save_button'),
                      onPressed: (_submitting || isRevoked)
                          ? null
                          : () => _save(device),
                      icon: _submitting
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.save_outlined),
                      label: Text(_submitting ? 'Saving...' : 'Save Changes'),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
