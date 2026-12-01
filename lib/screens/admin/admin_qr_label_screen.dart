import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../models/physical_device_model.dart';
import '../../models/provisioned_device_result.dart';
import '../../providers/admin_provisioning_provider.dart';
import 'admin_guard.dart';

/// Displays the provisioned device QR code label (when created in the current
/// admin session) and device metadata, allowing export/printing to attach to
/// the physical ScaleVision hardware.
class AdminQrLabelScreen extends StatefulWidget {
  const AdminQrLabelScreen({super.key, this.result, this.device})
    : assert(result != null || device != null);

  final ProvisionedDeviceResult? result;
  final PhysicalDevice? device;

  @override
  State<AdminQrLabelScreen> createState() => _AdminQrLabelScreenState();
}

class _AdminQrLabelScreenState extends State<AdminQrLabelScreen> {
  bool _exporting = false;

  Future<void> _exportLabel() async {
    final result = widget.result;
    if (result == null) return;
    setState(() => _exporting = true);
    try {
      final file = await context
          .read<AdminProvisioningProvider>()
          .exportQrLabel(device: result.device, claimQrUri: result.claimQrUri);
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
    final result = widget.result;
    final device = result?.device ?? widget.device!;

    return AdminGuard(
      child: Scaffold(
        appBar: AppBar(title: const Text('Device QR Label')),
        body: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (result != null && !result.persistedToFirebase) ...[
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.red.shade50,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: Colors.red.shade300),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.warning_amber_rounded,
                          color: Colors.red.shade700,
                        ),
                        const SizedBox(width: 10),
                        const Expanded(
                          child: Text(
                            'Local Debug Only — Not saved to Firebase RTDB. Live Firebase household accounts cannot scan this QR code.',
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                ] else if (result != null && result.persistedToFirebase) ...[
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.green.shade50,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: Colors.green.shade300),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.verified_outlined,
                          color: Colors.green.shade700,
                        ),
                        const SizedBox(width: 10),
                        const Expanded(
                          child: Text(
                            'Verified in Firebase RTDB — Ready for household QR scan.',
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.amber.shade50,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: Colors.amber.shade300),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.security_outlined, color: Colors.amber),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          result != null
                              ? 'One-time claim QR label: export or print now before leaving this screen. Claim credentials are not stored in plaintext.'
                              : 'Claim token protection active: plaintext claim tokens are never stored in Firebase or SQLite, so the scannable QR image is only available during the provisioning session.',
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
                        if (result != null)
                          Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(color: Colors.grey.shade300),
                            ),
                            child: QrImageView(
                              data: result.claimQrUri,
                              version: QrVersions.auto,
                              size: 220,
                              backgroundColor: Colors.white,
                            ),
                          )
                        else
                          Container(
                            padding: const EdgeInsets.all(16),
                            decoration: BoxDecoration(
                              color: Colors.grey.shade100,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(color: Colors.grey.shade300),
                            ),
                            child: const Column(
                              children: [
                                Icon(
                                  Icons.qr_code_2,
                                  size: 64,
                                  color: Colors.grey,
                                ),
                                SizedBox(height: 8),
                                Text(
                                  'QR image unavailable after session restart\n(hash-protected claim credential)',
                                  textAlign: TextAlign.center,
                                ),
                              ],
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
                if (result != null) ...[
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
                ],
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
