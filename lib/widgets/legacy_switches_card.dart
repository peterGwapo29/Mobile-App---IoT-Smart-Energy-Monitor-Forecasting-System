import 'package:flutter/material.dart';

import '../services/relay_control_service.dart';

class _LegacySlotDef {
  const _LegacySlotDef({
    required this.gangId,
    required this.label,
    required this.path,
  });

  final String gangId;
  final String label;
  final String path;
}

/// Preserves backward-compatible control of existing ESP32 switch firmware
/// paths (`switches/switch_gang_1/relayCmd` and `switches/switch_gang_2/relayCmd`)
/// for any slot not already bound to a QR-registered household device.
class LegacySwitchesCard extends StatefulWidget {
  const LegacySwitchesCard({
    super.key,
    required this.relayService,
    required this.boundLegacyPaths,
    this.isOffline = false,
  });

  final RelayControlService relayService;
  final Set<String> boundLegacyPaths;
  final bool isOffline;

  static const List<_LegacySlotDef> _slots = <_LegacySlotDef>[
    _LegacySlotDef(
      gangId: 'gang_1',
      label: 'Switch 1',
      path: 'switches/switch_gang_1/relayCmd',
    ),
    _LegacySlotDef(
      gangId: 'gang_2',
      label: 'Switch 2',
      path: 'switches/switch_gang_2/relayCmd',
    ),
  ];

  @override
  State<LegacySwitchesCard> createState() => _LegacySwitchesCardState();
}

class _LegacySwitchesCardState extends State<LegacySwitchesCard> {
  final Set<String> _inFlightPaths = <String>{};
  final Map<String, String> _errorsByPath = <String, String>{};

  Future<void> _toggleLegacySlot(_LegacySlotDef slot, bool nextState) async {
    if (_inFlightPaths.contains(slot.path)) return;
    setState(() {
      _inFlightPaths.add(slot.path);
      _errorsByPath.remove(slot.path);
    });

    try {
      await widget.relayService.setGangRelay(
        deviceId: 'legacy_switches',
        gangId: slot.gangId,
        state: nextState,
        legacyRelayPath: slot.path,
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorsByPath[slot.path] = 'Failed to update ${slot.label}: $e';
      });
    } finally {
      if (mounted) {
        setState(() {
          _inFlightPaths.remove(slot.path);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final visibleSlots = LegacySwitchesCard._slots
        .where((s) => !widget.boundLegacyPaths.contains(s.path))
        .toList();
    if (visibleSlots.isEmpty) {
      return const SizedBox.shrink();
    }

    return Card(
      key: const ValueKey('legacy_switches_card'),
      margin: const EdgeInsets.only(top: 4, bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                CircleAvatar(
                  backgroundColor: Colors.indigo.shade50,
                  foregroundColor: Colors.indigo.shade700,
                  child: const Icon(Icons.settings_input_component_outlined),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Legacy ESP32 Switches',
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w700),
                      ),
                      Text(
                        'Direct hardware paths · Requested state (no feedback)',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: Colors.grey.shade700,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const Divider(height: 18),
            for (var i = 0; i < visibleSlots.length; i++) ...[
              if (i > 0) const Divider(height: 1),
              _buildSlotRow(context, visibleSlots[i]),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildSlotRow(BuildContext context, _LegacySlotDef slot) {
    final inFlight = _inFlightPaths.contains(slot.path);
    final localError = _errorsByPath[slot.path];

    return StreamBuilder<bool>(
      stream: widget.relayService.watchGangRelayCommand(
        deviceId: 'legacy_switches',
        gangId: slot.gangId,
        legacyRelayPath: slot.path,
      ),
      builder: (context, snapshot) {
        final hasError = snapshot.hasError;
        final isLoading =
            !snapshot.hasData &&
            !hasError &&
            snapshot.connectionState == ConnectionState.waiting;
        final currentVal = snapshot.data == true;

        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      slot.label,
                      style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    if (localError != null)
                      Text(
                        localError,
                        style: TextStyle(
                          color: Colors.red.shade800,
                          fontSize: 12,
                        ),
                      )
                    else if (hasError)
                      Text(
                        'Connection error: ${snapshot.error}',
                        style: TextStyle(
                          color: Colors.red.shade800,
                          fontSize: 12,
                        ),
                      )
                    else if (isLoading)
                      Text(
                        'Connecting to ${slot.path}...',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: Colors.grey.shade700,
                        ),
                      )
                    else
                      Text(
                        widget.isOffline
                            ? 'Offline · Last state: ${currentVal ? 'ON' : 'OFF'}'
                            : 'Requested ${currentVal ? 'ON' : 'OFF'} · ${slot.path}',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: Colors.grey.shade700,
                        ),
                      ),
                  ],
                ),
              ),
              if (inFlight || isLoading)
                const SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              else
                Switch(
                  key: ValueKey('legacy_switch_${slot.gangId}'),
                  value: currentVal,
                  onChanged: hasError
                      ? null
                      : (nextState) => _toggleLegacySlot(slot, nextState),
                ),
            ],
          ),
        );
      },
    );
  }
}
