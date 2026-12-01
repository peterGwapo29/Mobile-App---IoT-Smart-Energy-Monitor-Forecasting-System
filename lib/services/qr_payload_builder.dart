import '../models/physical_device_model.dart';
import '../models/qr_payload_model.dart';

/// Builds Phase 3-compatible ScaleVision QR payloads and round-trip validates
/// every generated URI through [QrPayload.parse].
class QrPayloadBuilder {
  const QrPayloadBuilder._();

  static String buildClaimUri({
    required String deviceId,
    required String claimToken,
    ScaleDeviceType? typeHint,
  }) {
    final params = <String, String>{
      'v': QrPayload.maxSupportedVersion.toString(),
      'id': deviceId.trim(),
      't': claimToken.trim(),
      if (typeHint != null && typeHint != ScaleDeviceType.unknown)
        'hint': typeHint.wireValue,
    };

    final uri = Uri(
      scheme: QrPayload.expectedScheme,
      host: QrPayload.expectedHost,
      queryParameters: params,
    ).toString();

    // Guarantees every provisioned QR label is immediately readable by Phase 3.
    QrPayload.parse(uri);
    return uri;
  }
}
