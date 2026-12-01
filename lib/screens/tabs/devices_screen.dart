import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../models/household_device_model.dart';
import '../../models/relay_command_model.dart';
import '../../models/room_model.dart';
import '../../models/sync_queue_item.dart';
import '../../providers/device_provider.dart';
import '../../providers/sync_status_provider.dart';
import '../../services/voice_speech_service.dart';
import '../../widgets/device_card.dart';
import '../../widgets/edit_device_sheet.dart';
import '../../widgets/legacy_switches_card.dart';
import '../../widgets/voice_command_sheet.dart';

/// Dynamic multi-gang household Devices screen organized by room and wired to
/// [DeviceProvider], preserving backward-compatible legacy Switch 1 / Switch 2
/// ESP32 relay paths.
class DevicesScreen extends StatefulWidget {
  const DevicesScreen({super.key});

  @override
  State<DevicesScreen> createState() => _DevicesScreenState();
}

class _DevicesScreenState extends State<DevicesScreen> {
  static const String _unassignedFilter = '__unassigned__';
  String? _selectedRoomFilter;

  Future<void> _handleToggleGang(
    DeviceProvider provider,
    String deviceId,
    String gangId,
    bool nextState,
  ) async {
    try {
      final snapshot = await provider.sendGangRelayCommand(
        deviceId: deviceId,
        gangId: gangId,
        state: nextState,
      );
      if (!mounted) return;
      if (snapshot.isQueuedOffline) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Offline: relay command queued and will sync on reconnect.',
            ),
          ),
        );
      }
    } on RelayRoutingException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  Future<void> _handleRetryGang(
    DeviceProvider provider,
    String deviceId,
    String gangId,
  ) async {
    try {
      await provider.retryGangCommand(deviceId, gangId);
    } on RelayRoutingException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  Future<void> _openEditSheet(RegisteredDeviceView view) async {
    await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (_) => EditDeviceSheet(view: view),
    );
  }

  Future<void> _openVoiceSheet(RegisteredDeviceView view) async {
    final existingSpeech = Provider.of<VoiceSpeechService?>(
      context,
      listen: false,
    );
    final localSpeech = existingSpeech == null ? VoiceSpeechService() : null;
    try {
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        builder: (_) => VoiceCommandSheet(
          deviceId: view.deviceId,
          speechService: existingSpeech ?? localSpeech!,
        ),
      );
    } finally {
      localSpeech?.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    final provider = Provider.of<DeviceProvider?>(context);
    final syncProvider = Provider.of<SyncStatusProvider?>(context);

    if (provider == null) {
      return const Scaffold(
        body: Center(child: Text('Device provider unavailable.')),
      );
    }

    final rooms = provider.rooms;
    final roomNamesById = <String, String>{
      for (final r in rooms) r.roomId: r.name,
    };
    final allDevices = provider.devices;
    final unassigned = provider.unassignedDevices;
    final boundLegacyPaths = provider.boundLegacyRelayPaths;
    final isOffline = syncProvider?.state == AppSyncState.offline;

    // Reset stale room filter if that room was deleted.
    if (_selectedRoomFilter != null &&
        _selectedRoomFilter != _unassignedFilter &&
        !roomNamesById.containsKey(_selectedRoomFilter)) {
      _selectedRoomFilter = null;
    }

    return Scaffold(
      appBar: AppBar(title: const Text('Devices')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 92),
        children: [
          if (rooms.isNotEmpty || unassigned.isNotEmpty) ...[
            _buildRoomFilterBar(rooms, allDevices.length, unassigned.length),
            const SizedBox(height: 12),
          ],
          if (allDevices.isEmpty)
            _buildEmptyDevicesCard(context)
          else
            ..._buildGroupedDeviceSections(
              context: context,
              provider: provider,
              rooms: rooms,
              roomNamesById: roomNamesById,
              unassigned: unassigned,
            ),
          LegacySwitchesCard(
            relayService: provider.relayService,
            boundLegacyPaths: boundLegacyPaths,
            isOffline: isOffline,
          ),
        ],
      ),
    );
  }

  Widget _buildRoomFilterBar(
    List<RoomModel> rooms,
    int totalCount,
    int unassignedCount,
  ) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          ChoiceChip(
            label: Text('All ($totalCount)'),
            selected: _selectedRoomFilter == null,
            onSelected: (_) => setState(() => _selectedRoomFilter = null),
          ),
          const SizedBox(width: 8),
          for (final room in rooms) ...[
            ChoiceChip(
              label: Text(room.name),
              selected: _selectedRoomFilter == room.roomId,
              onSelected: (_) =>
                  setState(() => _selectedRoomFilter = room.roomId),
            ),
            const SizedBox(width: 8),
          ],
          if (unassignedCount > 0 || _selectedRoomFilter == _unassignedFilter)
            ChoiceChip(
              label: Text('Unassigned ($unassignedCount)'),
              selected: _selectedRoomFilter == _unassignedFilter,
              onSelected: (_) =>
                  setState(() => _selectedRoomFilter = _unassignedFilter),
            ),
        ],
      ),
    );
  }

  Widget _buildEmptyDevicesCard(BuildContext context) {
    return Card(
      key: const ValueKey('empty_devices_card'),
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          children: [
            Icon(Icons.qr_code_scanner, size: 40, color: Colors.teal.shade700),
            const SizedBox(height: 10),
            Text(
              'No Registered Devices Yet',
              style: Theme.of(
                context,
              ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 6),
            Text(
              'Tap Add Device below to scan a ScaleVision device QR code and register its switches or outlets.',
              textAlign: TextAlign.center,
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: Colors.grey.shade700),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _buildGroupedDeviceSections({
    required BuildContext context,
    required DeviceProvider provider,
    required List<RoomModel> rooms,
    required Map<String, String> roomNamesById,
    required List<RegisteredDeviceView> unassigned,
  }) {
    final sections = <Widget>[];

    if (_selectedRoomFilter == null) {
      for (final room in rooms) {
        final roomDevices = provider.devicesInRoom(room.roomId);
        if (roomDevices.isEmpty) continue;
        sections.addAll(
          _buildRoomSection(
            context: context,
            provider: provider,
            title: room.name,
            devices: roomDevices,
            roomNamesById: roomNamesById,
          ),
        );
      }
      if (unassigned.isNotEmpty) {
        sections.addAll(
          _buildRoomSection(
            context: context,
            provider: provider,
            title: 'Unassigned',
            devices: unassigned,
            roomNamesById: roomNamesById,
          ),
        );
      }
      return sections;
    }

    if (_selectedRoomFilter == _unassignedFilter) {
      if (unassigned.isEmpty) {
        sections.add(
          const Card(
            margin: EdgeInsets.only(bottom: 12),
            child: Padding(
              padding: EdgeInsets.all(16),
              child: Text('No unassigned devices.'),
            ),
          ),
        );
      } else {
        sections.addAll(
          _buildRoomSection(
            context: context,
            provider: provider,
            title: 'Unassigned',
            devices: unassigned,
            roomNamesById: roomNamesById,
          ),
        );
      }
      return sections;
    }

    final selectedId = _selectedRoomFilter!;
    final selectedName = roomNamesById[selectedId] ?? 'Room';
    final roomDevices = provider.devicesInRoom(selectedId);
    if (roomDevices.isEmpty) {
      sections.add(
        Card(
          key: ValueKey('empty_room_$selectedId'),
          margin: const EdgeInsets.only(bottom: 12),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Text('No devices assigned to $selectedName yet.'),
          ),
        ),
      );
    } else {
      sections.addAll(
        _buildRoomSection(
          context: context,
          provider: provider,
          title: selectedName,
          devices: roomDevices,
          roomNamesById: roomNamesById,
        ),
      );
    }
    return sections;
  }

  List<Widget> _buildRoomSection({
    required BuildContext context,
    required DeviceProvider provider,
    required String title,
    required List<RegisteredDeviceView> devices,
    required Map<String, String> roomNamesById,
  }) {
    return <Widget>[
      Padding(
        padding: const EdgeInsets.only(bottom: 8, top: 2),
        child: Row(
          children: [
            Text(
              title,
              style: Theme.of(
                context,
              ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(width: 6),
            Text(
              '(${devices.length})',
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: Colors.grey.shade700),
            ),
          ],
        ),
      ),
      for (final view in devices)
        DeviceCard(
          view: view,
          provider: provider,
          roomName: view.roomId != null ? roomNamesById[view.roomId] : null,
          onToggleGang: (gangId, nextState) =>
              _handleToggleGang(provider, view.deviceId, gangId, nextState),
          onRetryGang: (gangId) =>
              _handleRetryGang(provider, view.deviceId, gangId),
          onEdit: () => _openEditSheet(view),
          onVoiceCommand: view.isVoiceControlEnabled
              ? () => _openVoiceSheet(view)
              : null,
        ),
    ];
  }
}
