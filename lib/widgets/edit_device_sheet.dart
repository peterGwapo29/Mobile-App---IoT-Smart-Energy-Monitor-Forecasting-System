import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/gang_model.dart';
import '../models/household_device_model.dart';
import '../models/physical_device_model.dart';
import '../models/room_model.dart';
import '../providers/device_provider.dart';
import '../services/device_capability_resolver.dart';

/// Modal bottom sheet for editing household-owned device name, room assignment,
/// and per-gang display labels without ever altering physical hardware specs.
class EditDeviceSheet extends StatefulWidget {
  const EditDeviceSheet({super.key, required this.view});

  final RegisteredDeviceView view;

  @override
  State<EditDeviceSheet> createState() => _EditDeviceSheetState();
}

class _EditDeviceSheetState extends State<EditDeviceSheet> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _nameCtrl;
  late final Map<String, TextEditingController> _gangCtrls;

  String? _selectedRoomId;
  late bool _voiceCommandsEnabled;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _nameCtrl = TextEditingController(text: widget.view.displayName);
    _selectedRoomId = widget.view.roomId;
    _voiceCommandsEnabled = widget.view.isVoiceControlEnabled;

    final physicalSpecs = widget.view.physical?.orderedGangSpecs;
    if (physicalSpecs != null && physicalSpecs.isNotEmpty) {
      _gangCtrls = <String, TextEditingController>{
        for (final spec in physicalSpecs)
          spec.gangId: TextEditingController(
            text:
                widget.view.assignment.gangs[spec.gangId]?.customName ??
                'Gang ${spec.gangNumber}',
          ),
      };
    } else {
      _gangCtrls = <String, TextEditingController>{};
    }
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    for (final c in _gangCtrls.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _createRoom(DeviceProvider provider) async {
    final ctrl = TextEditingController();
    final createdName = await showDialog<String>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: const Text('New Room'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'Room name',
            hintText: 'e.g. Living Room',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogCtx).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              final text = ctrl.text.trim();
              if (text.isNotEmpty) {
                Navigator.of(dialogCtx).pop(text);
              }
            },
            child: const Text('Create'),
          ),
        ],
      ),
    );
    ctrl.dispose();

    if (createdName == null || !mounted) return;
    try {
      final RoomModel room = await provider.createRoom(createdName);
      if (!mounted) return;
      setState(() => _selectedRoomId = room.roomId);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = 'Could not create room: $e');
    }
  }

  Future<void> _save(DeviceProvider provider) async {
    if (!_formKey.currentState!.validate()) return;
    setState(() {
      _saving = true;
      _error = null;
    });

    try {
      final updatedGangs = Map<String, GangConfig>.from(
        widget.view.assignment.gangs,
      );
      for (final entry in _gangCtrls.entries) {
        final gangId = entry.key;
        final label = entry.value.text.trim();
        final existing = updatedGangs[gangId];
        updatedGangs[gangId] = existing != null
            ? existing.copyWith(customName: label)
            : GangConfig(gangId: gangId, customName: label);
      }

      final updatedAssignment = HouseholdDevice(
        deviceId: widget.view.deviceId,
        customName: _nameCtrl.text.trim(),
        roomId: _selectedRoomId,
        registeredAt: widget.view.assignment.registeredAt,
        voiceCommandsEnabled: DeviceCapabilityResolver.supportsVoiceCommands(
          widget.view.deviceType,
          enabled: _voiceCommandsEnabled,
        ),
        gangs: updatedGangs,
      );
      await provider.updateDevice(updatedAssignment);
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = 'Failed to save changes: $e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<DeviceProvider>();
    final rooms = provider.rooms;
    final roomValue = rooms.any((r) => r.roomId == _selectedRoomId)
        ? _selectedRoomId
        : null;
    final physicalSpecs =
        widget.view.physical?.orderedGangSpecs ?? <GangSpec>[];

    return Padding(
      padding: EdgeInsets.fromLTRB(
        16,
        16,
        16,
        16 + MediaQuery.of(context).viewInsets.bottom,
      ),
      child: Form(
        key: _formKey,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Edit Device',
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: _saving
                        ? null
                        : () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _nameCtrl,
                enabled: !_saving,
                decoration: const InputDecoration(
                  labelText: 'Device Name',
                  border: OutlineInputBorder(),
                ),
                validator: (v) => (v == null || v.trim().isEmpty)
                    ? 'Device name is required.'
                    : null,
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: DropdownButtonFormField<String?>(
                      initialValue: roomValue,
                      decoration: const InputDecoration(
                        labelText: 'Room Assignment',
                        border: OutlineInputBorder(),
                      ),
                      items: <DropdownMenuItem<String?>>[
                        const DropdownMenuItem<String?>(
                          value: null,
                          child: Text('Unassigned'),
                        ),
                        ...rooms.map(
                          (r) => DropdownMenuItem<String?>(
                            value: r.roomId,
                            child: Text(r.name),
                          ),
                        ),
                      ],
                      onChanged: _saving
                          ? null
                          : (val) => setState(() => _selectedRoomId = val),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.outlined(
                    tooltip: 'Add room',
                    onPressed: _saving ? null : () => _createRoom(provider),
                    icon: const Icon(Icons.add),
                  ),
                ],
              ),
              if (physicalSpecs.isNotEmpty) ...[
                const SizedBox(height: 16),
                Text(
                  'Gang Labels (${physicalSpecs.length} physical gang${physicalSpecs.length == 1 ? '' : 's'})',
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                const SizedBox(height: 8),
                for (final spec in physicalSpecs) ...[
                  TextFormField(
                    controller: _gangCtrls[spec.gangId],
                    enabled: !_saving,
                    decoration: InputDecoration(
                      labelText: 'Gang ${spec.gangNumber} Label',
                      border: const OutlineInputBorder(),
                    ),
                    validator: (v) => (v == null || v.trim().isEmpty)
                        ? 'Gang ${spec.gangNumber} label is required.'
                        : null,
                  ),
                  const SizedBox(height: 10),
                ],
              ],
              if (widget.view.deviceType == ScaleDeviceType.switchDevice) ...[
                const SizedBox(height: 6),
                SwitchListTile(
                  key: const ValueKey('edit_voice_commands_toggle'),
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Enable Voice Commands'),
                  subtitle: const Text(
                    'Use spoken commands targeting your gang names.',
                  ),
                  value: _voiceCommandsEnabled,
                  onChanged: _saving
                      ? null
                      : (v) => setState(() => _voiceCommandsEnabled = v),
                ),
              ],
              if (_error != null) ...[
                Text(
                  _error!,
                  style: TextStyle(color: Colors.red.shade800, fontSize: 13),
                ),
                const SizedBox(height: 8),
              ],
              FilledButton(
                onPressed: _saving ? null : () => _save(provider),
                child: Text(_saving ? 'Saving...' : 'Save Changes'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
