import 'physical_device_model.dart';

/// Transient in-memory result returned immediately after provisioning a device.
///
/// Contains the one-time [claimQrUri] for immediate QR preview and label export.
/// Never persist [claimQrUri] to Firebase RTDB, SQLite, or application logs.
class ProvisionedDeviceResult {
  const ProvisionedDeviceResult({
    required this.device,
    required this.claimQrUri,
    required this.provisionedAt,
  });

  final PhysicalDevice device;
  final String claimQrUri;
  final DateTime provisionedAt;

  @override
  String toString() =>
      'ProvisionedDeviceResult(deviceId: ${device.deviceId}, model: ${device.hardwareModel}, claimQrUri: [REDACTED])';
}
