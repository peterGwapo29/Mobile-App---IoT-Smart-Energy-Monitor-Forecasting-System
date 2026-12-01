import 'package:flutter/material.dart';

enum RegistrationResultType {
  success,
  alreadyRegistered,
  offlinePending,
  error,
}

/// Displays the final outcome of a QR device registration attempt.
class RegistrationResultScreen extends StatelessWidget {
  const RegistrationResultScreen({
    super.key,
    required this.type,
    required this.title,
    required this.message,
    this.deviceId,
    this.deviceName,
    this.deviceTypeLabel,
    this.gangCount,
    this.roomName,
  });

  factory RegistrationResultScreen.success({
    required String deviceId,
    required String deviceName,
    required String deviceTypeLabel,
    required int gangCount,
    String? roomName,
  }) {
    return RegistrationResultScreen(
      type: RegistrationResultType.success,
      title: 'Device Registered',
      message: 'Your device has been verified and linked to your household.',
      deviceId: deviceId,
      deviceName: deviceName,
      deviceTypeLabel: deviceTypeLabel,
      gangCount: gangCount,
      roomName: roomName,
    );
  }

  factory RegistrationResultScreen.alreadyRegistered({
    required String deviceId,
    String? message,
  }) {
    return RegistrationResultScreen(
      type: RegistrationResultType.alreadyRegistered,
      title: 'Already Registered',
      message:
          message ??
          'This device is already registered to your household. No duplicate link was created.',
      deviceId: deviceId,
    );
  }

  factory RegistrationResultScreen.offlinePending({required String deviceId}) {
    return RegistrationResultScreen(
      type: RegistrationResultType.offlinePending,
      title: 'Pending Verification',
      message:
          'Pending Verification — Internet connection required to register this device.',
      deviceId: deviceId,
    );
  }

  factory RegistrationResultScreen.error({
    required String title,
    required String message,
    String? deviceId,
  }) {
    return RegistrationResultScreen(
      type: RegistrationResultType.error,
      title: title,
      message: message,
      deviceId: deviceId,
    );
  }

  final RegistrationResultType type;
  final String title;
  final String message;
  final String? deviceId;
  final String? deviceName;
  final String? deviceTypeLabel;
  final int? gangCount;
  final String? roomName;

  @override
  Widget build(BuildContext context) {
    final (IconData icon, Color color) = switch (type) {
      RegistrationResultType.success => (
        Icons.check_circle_outline,
        const Color(0xFF1D9E75),
      ),
      RegistrationResultType.alreadyRegistered => (
        Icons.info_outline,
        Colors.blue.shade700,
      ),
      RegistrationResultType.offlinePending => (
        Icons.cloud_off_outlined,
        Colors.amber.shade800,
      ),
      RegistrationResultType.error => (
        Icons.error_outline,
        Colors.red.shade700,
      ),
    };

    return Scaffold(
      appBar: AppBar(title: Text(title)),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Spacer(),
              Icon(icon, size: 72, color: color),
              const SizedBox(height: 16),
              Text(
                title,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 12),
              Text(
                message,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyMedium,
              ),
              if (type == RegistrationResultType.success ||
                  (deviceId != null && deviceId!.isNotEmpty)) ...[
                const SizedBox(height: 20),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (deviceName != null && deviceName!.isNotEmpty)
                          _InfoRow(label: 'Device Name', value: deviceName!),
                        if (deviceTypeLabel != null &&
                            deviceTypeLabel!.isNotEmpty)
                          _InfoRow(label: 'Type', value: deviceTypeLabel!),
                        if (gangCount != null)
                          _InfoRow(label: 'Gangs', value: '$gangCount'),
                        if (roomName != null && roomName!.isNotEmpty)
                          _InfoRow(label: 'Room', value: roomName!),
                        if (deviceId != null && deviceId!.isNotEmpty)
                          _InfoRow(label: 'Device ID', value: deviceId!),
                      ],
                    ),
                  ),
                ),
              ],
              const Spacer(),
              FilledButton(
                onPressed: () {
                  Navigator.of(context).popUntil((route) => route.isFirst);
                },
                child: const Text('Done'),
              ),
              if (type == RegistrationResultType.error) ...[
                const SizedBox(height: 8),
                OutlinedButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('Back'),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            label,
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: Colors.grey.shade700),
          ),
          Flexible(
            child: Text(
              value,
              textAlign: TextAlign.end,
              style: Theme.of(
                context,
              ).textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w500),
            ),
          ),
        ],
      ),
    );
  }
}
