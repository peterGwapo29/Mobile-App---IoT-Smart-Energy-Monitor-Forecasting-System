import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../models/gang_model.dart';
import '../../models/physical_device_model.dart';
import '../../providers/device_provider.dart';
import '../../services/device_capability_resolver.dart';
import '../../services/device_registry_service.dart';
import 'registration_result_screen.dart';

/// Displays trusted device metadata from `/device_registry` and collects
/// household-specific configuration (device name, room, gang labels) prior
/// to executing an atomic claim.
class DeviceSetupScreen extends StatefulWidget {
  const DeviceSetupScreen({
    super.key,
    required this.device,
    required this.claimTokenHash,
  });

  final PhysicalDevice device;
  final String claimTokenHash;

  @override
  State<DeviceSetupScreen> createState() => _DeviceSetupScreenState();
}

class _DeviceSetupScreenState extends State<DeviceSetupScreen> {
  static final RegExp _controlChars = RegExp(r'[\x00-\x1F\x7F]');
  static const int _maxDeviceNameLength = 50;
  static const int _maxGangLabelLength = 40;

  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _deviceNameController;
  late final Map<String, TextEditingController> _gangControllers;

  String? _selectedRoomId;
  late bool _voiceCommandsEnabled;
  bool _submitting = false;
  String? _submitError;

  @override
  void initState() {
    super.initState();
    _voiceCommandsEnabled =
        widget.device.deviceType == ScaleDeviceType.switchDevice;
    final title = widget.device.inventoryLabel?.trim() ?? '';
    final defaultName = title.isNotEmpty
        ? title
        : (widget.device.hardwareModel.trim().isNotEmpty
              ? widget.device.hardwareModel.trim()
              : widget.device.deviceType.displayLabel);
    _deviceNameController = TextEditingController(text: defaultName);
    _gangControllers = <String, TextEditingController>{
      for (final spec in widget.device.orderedGangSpecs)
        spec.gangId: TextEditingController(text: 'Gang ${spec.gangNumber}'),
    };
  }

  @override
  void dispose() {
    _deviceNameController.dispose();
    for (final c in _gangControllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  String? _validateLabel(String? value, String fieldName, int maxLength) {
    final trimmed = value?.trim() ?? '';
    if (trimmed.isEmpty) {
      return '$fieldName is required.';
    }
    if (trimmed.length > maxLength) {
      return '$fieldName must be at most $maxLength characters.';
    }
    if (_controlChars.hasMatch(trimmed)) {
      return '$fieldName contains invalid characters.';
    }
    return null;
  }

  Future<void> _showCreateRoomDialog(DeviceProvider provider) async {
    final createdName = await showDialog<String>(
      context: context,
      builder: (_) => _CreateRoomDialog(
        validator: (value) => _validateLabel(value, 'Room name', 40),
      ),
    );

    if (createdName == null || !mounted) return;
    try {
      final room = await provider.createRoom(createdName);
      if (!mounted) return;
      setState(() {
        _selectedRoomId = room.roomId;
      });
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Could not create room: $e')));
    }
  }

  Future<void> _confirmRegistration() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() {
      _submitting = true;
      _submitError = null;
    });

    final provider = context.read<DeviceProvider>();
    final specs = widget.device.orderedGangSpecs;
    final gangs = <String, GangConfig>{
      for (final spec in specs)
        spec.gangId: GangConfig(
          gangId: spec.gangId,
          customName: _gangControllers[spec.gangId]!.text.trim(),
        ),
    };

    String? selectedRoomName;
    if (_selectedRoomId != null) {
      for (final r in provider.rooms) {
        if (r.roomId == _selectedRoomId) {
          selectedRoomName = r.name;
          break;
        }
      }
    }

    try {
      await provider.registerDevice(
        device: widget.device,
        customName: _deviceNameController.text.trim(),
        roomId: _selectedRoomId,
        gangs: gangs,
        claimTokenHash: widget.claimTokenHash,
        voiceCommandsEnabled:
            widget.device.deviceType == ScaleDeviceType.switchDevice &&
            _voiceCommandsEnabled,
      );

      if (!mounted) return;
      await Navigator.of(context).pushReplacement(
        MaterialPageRoute(
          builder: (_) => RegistrationResultScreen.success(
            deviceId: widget.device.safeDisplayId,
            deviceName: _deviceNameController.text.trim(),
            deviceTypeLabel: widget.device.deviceType.displayLabel,
            gangCount: widget.device.gangCount,
            roomName: selectedRoomName,
          ),
        ),
      );
    } on DeviceRegistrationException catch (e) {
      if (!mounted) return;
      if (e.code == DeviceRegistrationErrorCode.alreadyClaimedBySelf) {
        await Navigator.of(context).pushReplacement(
          MaterialPageRoute(
            builder: (_) => RegistrationResultScreen.alreadyRegistered(
              deviceId: widget.device.safeDisplayId,
              message: e.message,
            ),
          ),
        );
        return;
      }
      setState(() {
        _submitting = false;
        _submitError = e.message;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _submitError =
            'Registration failed. Please check your connection and try again.';
      });
    }
  }

  List<String> _capabilityLabels() {
    final c = DeviceCapabilityResolver.resolveCapabilities(
      widget.device.deviceType,
    );
    final labels = <String>[];
    if (c.relayControl) labels.add('Relay Control');
    if (c.electricityMonitoring) labels.add('Energy Monitoring');
    if (c.voltageMonitoring) labels.add('Voltage');
    if (c.currentMonitoring) labels.add('Current');
    if (c.activePowerMonitoring) labels.add('Active Power');
    if (c.energyMonitoring) labels.add('Energy (kWh)');
    if (c.powerFactorMonitoring) labels.add('Power Factor');
    if (c.frequencyMonitoring) labels.add('Frequency');
    return labels;
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<DeviceProvider>();
    final specs = widget.device.orderedGangSpecs;
    final capabilities = _capabilityLabels();
    final roomIds = provider.rooms.map((r) => r.roomId).toSet();
    final effectiveRoomId =
        (_selectedRoomId != null && roomIds.contains(_selectedRoomId))
        ? _selectedRoomId
        : null;

    return Scaffold(
      appBar: AppBar(title: const Text('Device Setup')),
      body: SafeArea(
        child: Form(
          key: _formKey,
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(
                              widget.device.deviceType == ScaleDeviceType.socket
                                  ? Icons.outlet_outlined
                                  : Icons.toggle_on_outlined,
                              color: Theme.of(context).colorScheme.primary,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                widget.device.deviceType.displayLabel,
                                style: Theme.of(context).textTheme.titleMedium,
                              ),
                            ),
                            Chip(
                              label: const Text('Unclaimed'),
                              visualDensity: VisualDensity.compact,
                              backgroundColor: Colors.green.shade100,
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Text(
                          'Model: ${widget.device.hardwareModel.isNotEmpty ? widget.device.hardwareModel : 'ScaleVision Device'}',
                        ),
                        Text('Device ID: ${widget.device.safeDisplayId}'),
                        Text('Gangs: ${widget.device.gangCount}'),
                        if (capabilities.isNotEmpty) ...[
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: capabilities
                                .map(
                                  (label) => Chip(
                                    label: Text(label),
                                    visualDensity: VisualDensity.compact,
                                  ),
                                )
                                .toList(),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                TextFormField(
                  controller: _deviceNameController,
                  enabled: !_submitting,
                  maxLength: _maxDeviceNameLength,
                  decoration: const InputDecoration(
                    labelText: 'Device Name',
                    hintText: 'e.g. Bedroom Switch',
                    border: OutlineInputBorder(),
                  ),
                  validator: (value) => _validateLabel(
                    value,
                    'Device name',
                    _maxDeviceNameLength,
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: DropdownButtonFormField<String?>(
                        initialValue: effectiveRoomId,
                        decoration: const InputDecoration(
                          labelText: 'Room (optional)',
                          border: OutlineInputBorder(),
                        ),
                        items: [
                          const DropdownMenuItem<String?>(
                            value: null,
                            child: Text('No room assigned'),
                          ),
                          ...provider.rooms.map(
                            (room) => DropdownMenuItem<String?>(
                              value: room.roomId,
                              child: Text(room.name),
                            ),
                          ),
                        ],
                        onChanged: _submitting
                            ? null
                            : (value) =>
                                  setState(() => _selectedRoomId = value),
                      ),
                    ),
                    const SizedBox(width: 8),
                    IconButton.outlined(
                      tooltip: 'Create new room',
                      onPressed: _submitting
                          ? null
                          : () => _showCreateRoomDialog(provider),
                      icon: const Icon(Icons.add),
                    ),
                  ],
                ),
                const SizedBox(height: 20),
                Text(
                  'Gang Labels (${specs.length})',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 4),
                Text(
                  'Customize household names for each physical gang.',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: 10),
                ...specs.map((spec) {
                  final hasRelay =
                      DeviceCapabilityResolver.supportsRelayControl(
                        widget.device.deviceType,
                        gangHasRelay: spec.hasRelay,
                      );
                  final hasMonitoring =
                      DeviceCapabilityResolver.supportsEnergyMonitoring(
                        widget.device.deviceType,
                        gangHasMonitoring: spec.hasMonitoring,
                      );
                  final sensorUid = spec.monitoringSerialNumber?.trim();
                  final hardwareInfo = <String>[
                    if (hasRelay) 'Relay',
                    if (hasMonitoring) 'Monitoring',
                    if (sensorUid != null && sensorUid.isNotEmpty)
                      'Sensor UID: $sensorUid',
                  ].join(' · ');

                  return Card(
                    margin: const EdgeInsets.only(bottom: 12),
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${spec.gangId} (Gang ${spec.gangNumber})${hardwareInfo.isNotEmpty ? ' • $hardwareInfo' : ''}',
                            style: Theme.of(context).textTheme.labelMedium,
                          ),
                          const SizedBox(height: 8),
                          TextFormField(
                            controller: _gangControllers[spec.gangId],
                            enabled: !_submitting,
                            maxLength: _maxGangLabelLength,
                            decoration: InputDecoration(
                              labelText: 'Gang ${spec.gangNumber} label',
                              border: const OutlineInputBorder(),
                            ),
                            validator: (value) => _validateLabel(
                              value,
                              'Gang ${spec.gangNumber} label',
                              _maxGangLabelLength,
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                }),
                if (widget.device.deviceType ==
                    ScaleDeviceType.switchDevice) ...[
                  const SizedBox(height: 8),
                  Text(
                    'Voice Commands',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 6),
                  Card(
                    key: const ValueKey('setup_voice_commands_card'),
                    margin: const EdgeInsets.only(bottom: 12),
                    child: SwitchListTile(
                      key: const ValueKey('setup_voice_commands_toggle'),
                      title: const Text('Enable Voice Commands'),
                      subtitle: Text(
                        _voiceCommandsEnabled
                            ? 'Control your switch lights using voice commands. Your gang names will automatically be used to identify the correct light.'
                            : 'Voice commands are disabled for this switch. You can enable them later in device settings.',
                      ),
                      value: _voiceCommandsEnabled,
                      onChanged: _submitting
                          ? null
                          : (val) =>
                                setState(() => _voiceCommandsEnabled = val),
                    ),
                  ),
                ],
                if (_submitError != null) ...[
                  const SizedBox(height: 8),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.red.shade50,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: Colors.red.shade200),
                    ),
                    child: Text(
                      _submitError!,
                      style: TextStyle(color: Colors.red.shade900),
                    ),
                  ),
                ],
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: _submitting ? null : _confirmRegistration,
                  icon: _submitting
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.verified_outlined),
                  label: Text(
                    _submitting ? 'Claiming Device...' : 'Confirm Registration',
                  ),
                ),
                const SizedBox(height: 8),
                TextButton(
                  onPressed: _submitting
                      ? null
                      : () => Navigator.of(context).pop(),
                  child: const Text('Cancel'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _CreateRoomDialog extends StatefulWidget {
  const _CreateRoomDialog({required this.validator});

  final String? Function(String? value) validator;

  @override
  State<_CreateRoomDialog> createState() => _CreateRoomDialogState();
}

class _CreateRoomDialogState extends State<_CreateRoomDialog> {
  final TextEditingController _controller = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Create Room'),
      content: TextField(
        controller: _controller,
        autofocus: true,
        maxLength: 40,
        decoration: InputDecoration(
          labelText: 'Room name',
          hintText: 'e.g. Living Room',
          errorText: _error,
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () {
            final err = widget.validator(_controller.text);
            if (err != null) {
              setState(() => _error = err);
              return;
            }
            Navigator.of(context).pop(_controller.text.trim());
          },
          child: const Text('Create'),
        ),
      ],
    );
  }
}
