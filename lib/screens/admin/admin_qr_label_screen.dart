import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../models/provisioned_device_result.dart';
import '../../providers/admin_provisioning_provider.dart';
import 'admin_guard.dart';

/// Displays the newly generated QR code label and allows exporting/printing it
/// for attachment to the physical ScaleVision hardware.
class AdminQrLabelScreen extends StatefulWidget {
  const AdminQrLabelScreen({super.key, required this.result});

  final ProvisionedDeviceResult result;

  @override
  State<AdminQrLabelScreen> createState() => _AdminQrLabelScreenState();
}

class _AdminQrLabelScreenState extends State<AdminQrLabelScreen> {
  bool _exporting = false;

  Future<void> _exportLabel() async {
    setState(() => _exporting = true);
    try {
      final file = await context
          .read<AdminProvisioningProvider>()
          .exportQrLabel(
            device: widget.result.device,
            claimQrUri: widget.result.claimQrUri,
          );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('QR label exported: ${file.uri.pathSegments.last}'),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Failed to export QR label: $e')));
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final device = widget.result.device;

    return AdminGuard(
      child: Scaffold(
        appBar: AppBar(title: const Text('Device QR Label')),
        body: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.amber.shade50,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: Colors.amber.shade300),
                  ),
                  child: const Row(
                    children: [
                      Icon(Icons.security_outlined, color: Colors.amber),
                      SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'One-time claim QR label: export or print now before leaving this screen. Claim credentials are not stored in plaintext.',
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 20),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      children: [
                        Text(
                          'ScaleVision Device Label',
                          style: Theme.of(context).textTheme.titleMedium
                              ?.copyWith(fontWeight: FontWeight.w600),
                        ),
                        const SizedBox(height: 16),
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: Colors.grey.shade300),
                          ),
                          child: QrImageView(
                            data: widget.result.claimQrUri,
                            version: QrVersions.auto,
                            size: 220,
                            backgroundColor: Colors.white,
                          ),
                        ),
                        const SizedBox(height: 16),
                        Text(
                          device.deviceId,
                          style: Theme.of(context).textTheme.titleLarge
                              ?.copyWith(fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: 8),
                        Text('Model: ${device.hardwareModel}'),
                        Text('Type: ${device.deviceType.displayLabel}'),
                        Text('Gangs: ${device.gangCount}'),
                        Text('Serial: ${device.serialNumber}'),
                        const SizedBox(height: 8),
                        Chip(
                          label: Text(
                            'Status: ${device.claimStatus.displayLabel}',
                          ),
                          backgroundColor: Colors.green.shade100,
                          visualDensity: VisualDensity.compact,
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 20),
                FilledButton.icon(
                  onPressed: _exporting ? null : _exportLabel,
                  icon: _exporting
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.print_outlined),
                  label: Text(
                    _exporting
                        ? 'Preparing Label...'
                        : 'Export / Print QR Label',
                  ),
                ),
                const SizedBox(height: 10),
                OutlinedButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('Back to Inventory'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
