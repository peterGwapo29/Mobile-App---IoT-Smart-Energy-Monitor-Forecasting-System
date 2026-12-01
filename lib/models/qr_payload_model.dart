import 'physical_device_model.dart';

enum QrParseErrorCode {
  empty,
  invalidFormat,
  invalidScheme,
  unsupportedVersion,
  missingDeviceId,
  missingClaimToken,
  unexpectedParameters,
  duplicateParameters,
  invalidHint,
}

class QrParseException implements Exception {
  const QrParseException(this.code, this.message);

  final QrParseErrorCode code;
  final String message;

  @override
  String toString() => 'QrParseException(${code.name}): $message';
}

/// Parsed ScaleVision QR payload.
///
/// Expected URI format:
/// `scalevision://claim?v=1&id=<deviceId>&t=<claimToken>&hint=<switch|socket>`
///
/// Security note: [typeHint] is strictly an untrusted UI hint. Authoritative
/// device type, gang count, capabilities, and ownership MUST be fetched from
/// `/device_registry/{deviceId}`.
class QrPayload {
  const QrPayload({
    required this.version,
    required this.deviceId,
    required this.claimToken,
    this.typeHint = ScaleDeviceType.unknown,
  });

  static const int maxSupportedVersion = 1;
  static const String expectedScheme = 'scalevision';
  static const String expectedHost = 'claim';
  static const Set<String> _allowedParams = <String>{'v', 'id', 't', 'hint'};
  static final RegExp _deviceIdPattern = RegExp(r'^[A-Za-z0-9_-]{4,64}$');

  final int version;
  final String deviceId;
  final String claimToken;
  final ScaleDeviceType typeHint;

  factory QrPayload.parse(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      throw const QrParseException(QrParseErrorCode.empty, 'QR code is empty.');
    }

    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasScheme || !uri.hasAuthority) {
      throw const QrParseException(
        QrParseErrorCode.invalidFormat,
        'Not a valid ScaleVision QR code.',
      );
    }

    if (uri.scheme.toLowerCase() != expectedScheme ||
        uri.host.toLowerCase() != expectedHost) {
      throw const QrParseException(
        QrParseErrorCode.invalidScheme,
        'QR code is not a ScaleVision device label.',
      );
    }

    if ((uri.path.isNotEmpty && uri.path != '/') || uri.hasFragment) {
      throw const QrParseException(
        QrParseErrorCode.invalidFormat,
        'Not a valid ScaleVision QR route.',
      );
    }

    final allParams = uri.queryParametersAll;
    for (final entry in allParams.entries) {
      if (!_allowedParams.contains(entry.key)) {
        throw const QrParseException(
          QrParseErrorCode.unexpectedParameters,
          'QR code contains unexpected parameters.',
        );
      }
      if (entry.value.length > 1) {
        throw const QrParseException(
          QrParseErrorCode.duplicateParameters,
          'QR code contains duplicate parameters.',
        );
      }
    }

    final versionStr = uri.queryParameters['v']?.trim();
    final version = int.tryParse(versionStr ?? '');
    if (version == null || version < 1 || version > maxSupportedVersion) {
      throw const QrParseException(
        QrParseErrorCode.unsupportedVersion,
        'Unsupported ScaleVision QR version. Please update the app.',
      );
    }

    final deviceId = uri.queryParameters['id']?.trim() ?? '';
    if (deviceId.isEmpty || !_deviceIdPattern.hasMatch(deviceId)) {
      throw const QrParseException(
        QrParseErrorCode.missingDeviceId,
        'QR code is missing a valid device identifier.',
      );
    }

    final claimToken = uri.queryParameters['t']?.trim() ?? '';
    if (claimToken.length < 16 || RegExp(r'\s').hasMatch(claimToken)) {
      throw const QrParseException(
        QrParseErrorCode.missingClaimToken,
        'QR code is missing a valid claim credential.',
      );
    }

    final rawHint = uri.queryParameters['hint']?.trim() ?? '';
    final hint = ScaleDeviceType.fromString(rawHint);
    if (rawHint.isNotEmpty && hint == ScaleDeviceType.unknown) {
      throw const QrParseException(
        QrParseErrorCode.invalidHint,
        'QR code contains an unsupported device hint.',
      );
    }

    return QrPayload(
      version: version,
      deviceId: deviceId,
      claimToken: claimToken,
      typeHint: hint,
    );
  }

  @override
  String toString() =>
      'QrPayload(version: $version, deviceId: $deviceId, typeHint: ${typeHint.wireValue}, claimToken: [REDACTED])';
}
