import 'dart:async';

import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:provider/provider.dart';

import '../../models/pending_registration_model.dart';
import '../../models/qr_payload_model.dart';
import '../../providers/device_provider.dart';
import '../../services/device_registry_service.dart';
import 'device_setup_screen.dart';
import 'registration_result_screen.dart';

typedef ScannerBuilder =
    Widget Function(
      BuildContext context,
      void Function(String rawQr) onQrDetected,
    );

/// Dedicated QR scanning screen for ScaleVision physical device registration.
class QrScanScreen extends StatefulWidget {
  const QrScanScreen({super.key, this.scannerBuilder});

  /// Optional builder for deterministic widget testing without camera hardware.
  final ScannerBuilder? scannerBuilder;

  @override
  State<QrScanScreen> createState() => _QrScanScreenState();
}

class _QrScanScreenState extends State<QrScanScreen> {
  MobileScannerController? _controller;
  bool _isProcessing = false;
  String? _errorMessage;
  List<PendingRegistration> _pendingItems = <PendingRegistration>[];

  @override
  void initState() {
    super.initState();
    if (widget.scannerBuilder == null) {
      _controller = MobileScannerController(
        detectionSpeed: DetectionSpeed.noDuplicates,
        formats: const <BarcodeFormat>[BarcodeFormat.qrCode],
      );
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadPending();
    });
  }

  Future<void> _loadPending() async {
    if (!mounted) return;
    final items = await context
        .read<DeviceProvider>()
        .loadPendingRegistrations();
    if (!mounted) return;
    setState(() {
      _pendingItems = items;
    });
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  Future<void> _handleRawQr(String raw) async {
    if (_isProcessing || !mounted) return;
    setState(() {
      _isProcessing = true;
      _errorMessage = null;
    });
    await _controller?.stop();

    if (!mounted) return;
    final provider = context.read<DeviceProvider>();

    try {
      final result = await provider.lookupDeviceForQr(raw);
      if (!mounted) return;
      await Navigator.of(context).pushReplacement(
        MaterialPageRoute(
          builder: (_) => DeviceSetupScreen(
            device: result.physicalDevice,
            claimTokenHash: result.claimTokenHash ?? '',
          ),
        ),
      );
    } on QrParseException catch (e) {
      if (!mounted) return;
      setState(() {
        _isProcessing = false;
        _errorMessage = e.message;
      });
    } on DeviceRegistrationException catch (e) {
      if (!mounted) return;
      if (e.code == DeviceRegistrationErrorCode.alreadyClaimedBySelf) {
        final safeId = _tryExtractSafeId(raw);
        await Navigator.of(context).pushReplacement(
          MaterialPageRoute(
            builder: (_) => RegistrationResultScreen.alreadyRegistered(
              deviceId: safeId,
              message: e.message,
            ),
          ),
        );
        return;
      }
      if (e.code == DeviceRegistrationErrorCode.offlinePending) {
        final safeId = _tryExtractSafeId(raw);
        await Navigator.of(context).pushReplacement(
          MaterialPageRoute(
            builder: (_) =>
                RegistrationResultScreen.offlinePending(deviceId: safeId),
          ),
        );
        return;
      }
      setState(() {
        _isProcessing = false;
        _errorMessage = e.message;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isProcessing = false;
        _errorMessage = 'Unable to process QR code. Please try again.';
      });
    }
  }

  String _tryExtractSafeId(String raw) {
    try {
      return QrPayload.parse(raw).deviceId;
    } catch (_) {
      return '';
    }
  }

  Future<void> _retryScan() async {
    setState(() {
      _errorMessage = null;
      _isProcessing = false;
    });
    try {
      await _controller?.start();
    } catch (_) {
      // Handled by MobileScanner errorBuilder when camera is unavailable.
    }
  }

  Future<void> _revalidatePending(PendingRegistration pending) async {
    if (_isProcessing) return;
    setState(() {
      _isProcessing = true;
      _errorMessage = null;
    });

    final provider = context.read<DeviceProvider>();
    try {
      final device = await provider.revalidatePendingRegistration(
        pending.deviceId,
      );
      if (!mounted) return;
      await Navigator.of(context).pushReplacement(
        MaterialPageRoute(
          builder: (_) => DeviceSetupScreen(
            device: device,
            claimTokenHash: pending.claimTokenHash,
          ),
        ),
      );
    } on DeviceRegistrationException catch (e) {
      if (!mounted) return;
      await _loadPending();
      if (!mounted) return;
      setState(() {
        _isProcessing = false;
        _errorMessage = e.message;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isProcessing = false;
        _errorMessage = 'Could not verify pending device right now.';
      });
    }
  }

  String _cameraErrorMessage(MobileScannerException error) {
    switch (error.errorCode) {
      case MobileScannerErrorCode.permissionDenied:
        return 'Camera permission was denied. Grant camera access to scan a device QR code.';
      case MobileScannerErrorCode.unsupported:
        return 'Camera QR scanning is not supported on this device.';
      default:
        return 'Camera is unavailable right now. Please check permissions and retry.';
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Scan Device QR'),
        actions: [
          if (_controller != null)
            IconButton(
              tooltip: 'Toggle flash',
              icon: const Icon(Icons.flash_on_outlined),
              onPressed: () => _controller?.toggleTorch(),
            ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (widget.scannerBuilder != null)
                    widget.scannerBuilder!(context, _handleRawQr)
                  else
                    MobileScanner(
                      controller: _controller,
                      onDetect: (capture) {
                        if (_isProcessing || _errorMessage != null) return;
                        for (final barcode in capture.barcodes) {
                          final raw = barcode.rawValue;
                          if (raw != null && raw.trim().isNotEmpty) {
                            unawaited(_handleRawQr(raw));
                            break;
                          }
                        }
                      },
                      errorBuilder: (context, error, child) {
                        return Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.no_photography_outlined,
                                  size: 56,
                                  color: Colors.red.shade400,
                                ),
                                const SizedBox(height: 12),
                                Text(
                                  _cameraErrorMessage(error),
                                  textAlign: TextAlign.center,
                                ),
                                const SizedBox(height: 16),
                                FilledButton.icon(
                                  onPressed: _retryScan,
                                  icon: const Icon(Icons.refresh),
                                  label: const Text('Retry Camera'),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  IgnorePointer(
                    child: Center(
                      child: Container(
                        width: 230,
                        height: 230,
                        decoration: BoxDecoration(
                          border: Border.all(
                            color: const Color(0xFF1D9E75),
                            width: 3,
                          ),
                          borderRadius: BorderRadius.circular(16),
                        ),
                      ),
                    ),
                  ),
                  if (_isProcessing)
                    Container(
                      color: Colors.black54,
                      child: const Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            CircularProgressIndicator(),
                            SizedBox(height: 12),
                            Text(
                              'Verifying device...',
                              style: TextStyle(color: Colors.white),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
            if (_errorMessage != null)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(16),
                color: Colors.red.shade50,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      _errorMessage!,
                      style: TextStyle(color: Colors.red.shade900),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: FilledButton.icon(
                            onPressed: _retryScan,
                            icon: const Icon(Icons.qr_code_scanner),
                            label: const Text('Scan Again'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        OutlinedButton(
                          onPressed: () => Navigator.of(context).pop(),
                          child: const Text('Cancel'),
                        ),
                      ],
                    ),
                  ],
                ),
              )
            else
              Padding(
                padding: const EdgeInsets.all(16),
                child: Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Align the ScaleVision device QR label inside the frame.',
                      ),
                    ),
                    TextButton(
                      onPressed: () => Navigator.of(context).pop(),
                      child: const Text('Cancel'),
                    ),
                  ],
                ),
              ),
            if (_pendingItems.isNotEmpty)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                color: Colors.amber.shade50,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Pending Offline Scans',
                      style: Theme.of(context).textTheme.labelLarge,
                    ),
                    ..._pendingItems.map(
                      (item) => ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text(item.deviceId),
                        subtitle: Text(
                          item.lastError ??
                              'Pending Verification — Internet connection required to register this device.',
                        ),
                        trailing: TextButton(
                          onPressed: _isProcessing
                              ? null
                              : () => _revalidatePending(item),
                          child: const Text('Verify'),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
