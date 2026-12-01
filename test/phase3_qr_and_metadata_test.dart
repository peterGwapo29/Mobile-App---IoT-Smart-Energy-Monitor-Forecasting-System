import 'package:flutter_test/flutter_test.dart';
import 'package:myapp/models/device_capabilities_model.dart';
import 'package:myapp/models/physical_device_model.dart';
import 'package:myapp/models/qr_payload_model.dart';
import 'package:myapp/services/claim_token_hasher.dart';

void main() {
  group('Phase 3 QR Payload Validation', () {
    const validToken = '9f4c2a8e7b1d6c0f3a5e8d2b4c7f1a9e';

    test('parses valid URI with and without optional hint', () {
      final withHint = QrPayload.parse(
        'scalevision://claim?v=1&id=SV-SW2-000142&t=$validToken&hint=socket',
      );
      expect(withHint.version, 1);
      expect(withHint.deviceId, 'SV-SW2-000142');
      expect(withHint.claimToken, validToken);
      expect(withHint.typeHint, ScaleDeviceType.socket);

      final withoutHint = QrPayload.parse(
        'scalevision://claim?v=1&id=SV-SW1-000001&t=$validToken',
      );
      expect(withoutHint.typeHint, ScaleDeviceType.unknown);
    });

    test('redacts claimToken in toString() and exception messages', () {
      final parsed = QrPayload.parse(
        'scalevision://claim?v=1&id=SV-SW2-000142&t=$validToken',
      );
      expect(parsed.toString(), isNot(contains(validToken)));
      expect(parsed.toString(), contains('[REDACTED]'));

      try {
        QrPayload.parse(
          'scalevision://claim?v=1&id=SV-SW2-000142&t=$validToken&extra=bad',
        );
        fail('Expected QrParseException');
      } on QrParseException catch (e) {
        expect(e.code, QrParseErrorCode.unexpectedParameters);
        expect(e.message, isNot(contains(validToken)));
        expect(e.toString(), isNot(contains(validToken)));
      }
    });

    test(
      'rejects empty, malformed, wrong scheme, route path, and fragment',
      () {
        expect(
          () => QrPayload.parse('   '),
          throwsA(
            isA<QrParseException>().having(
              (e) => e.code,
              'code',
              QrParseErrorCode.empty,
            ),
          ),
        );
        expect(
          () => QrPayload.parse('not a uri :::'),
          throwsA(isA<QrParseException>()),
        );
        expect(
          () => QrPayload.parse(
            'https://scalevision.app/claim?v=1&id=SV-1234&t=$validToken',
          ),
          throwsA(
            isA<QrParseException>().having(
              (e) => e.code,
              'code',
              QrParseErrorCode.invalidScheme,
            ),
          ),
        );
        expect(
          () => QrPayload.parse(
            'scalevision://claim/extra?v=1&id=SV-1234&t=$validToken',
          ),
          throwsA(
            isA<QrParseException>().having(
              (e) => e.code,
              'code',
              QrParseErrorCode.invalidFormat,
            ),
          ),
        );
        expect(
          () => QrPayload.parse(
            'scalevision://claim?v=1&id=SV-1234&t=$validToken#frag',
          ),
          throwsA(
            isA<QrParseException>().having(
              (e) => e.code,
              'code',
              QrParseErrorCode.invalidFormat,
            ),
          ),
        );
      },
    );

    test(
      'rejects missing/invalid deviceId, missing/short token, unsupported version',
      () {
        expect(
          () => QrPayload.parse('scalevision://claim?v=1&t=$validToken'),
          throwsA(
            isA<QrParseException>().having(
              (e) => e.code,
              'code',
              QrParseErrorCode.missingDeviceId,
            ),
          ),
        );
        expect(
          () =>
              QrPayload.parse('scalevision://claim?v=1&id=bad!&t=$validToken'),
          throwsA(
            isA<QrParseException>().having(
              (e) => e.code,
              'code',
              QrParseErrorCode.missingDeviceId,
            ),
          ),
        );
        expect(
          () =>
              QrPayload.parse('scalevision://claim?v=1&id=SV-1234&t=tooshort'),
          throwsA(
            isA<QrParseException>().having(
              (e) => e.code,
              'code',
              QrParseErrorCode.missingClaimToken,
            ),
          ),
        );
        expect(
          () => QrPayload.parse(
            'scalevision://claim?v=2&id=SV-1234&t=$validToken',
          ),
          throwsA(
            isA<QrParseException>().having(
              (e) => e.code,
              'code',
              QrParseErrorCode.unsupportedVersion,
            ),
          ),
        );
      },
    );

    test(
      'rejects duplicate query params, unexpected params, and invalid hint',
      () {
        expect(
          () => QrPayload.parse(
            'scalevision://claim?v=1&id=SV-1234&id=SV-9999&t=$validToken',
          ),
          throwsA(
            isA<QrParseException>().having(
              (e) => e.code,
              'code',
              QrParseErrorCode.duplicateParameters,
            ),
          ),
        );
        expect(
          () => QrPayload.parse(
            'scalevision://claim?v=1&id=SV-1234&t=$validToken&gangCount=8',
          ),
          throwsA(
            isA<QrParseException>().having(
              (e) => e.code,
              'code',
              QrParseErrorCode.unexpectedParameters,
            ),
          ),
        );
        expect(
          () => QrPayload.parse(
            'scalevision://claim?v=1&id=SV-1234&t=$validToken&hint=toaster',
          ),
          throwsA(
            isA<QrParseException>().having(
              (e) => e.code,
              'code',
              QrParseErrorCode.invalidHint,
            ),
          ),
        );
      },
    );

    test('ClaimTokenHasher produces deterministic SHA-256 hex digest', () {
      final h1 = ClaimTokenHasher.hashToken(validToken);
      final h2 = ClaimTokenHasher.hashToken('  $validToken  ');
      expect(h1, h2);
      expect(h1.length, 64);
      expect(h1, isNot(validToken));
    });
  });

  group('Phase 3 Device Metadata & Capability Validation', () {
    test('accepts valid 1-gang switch without assuming monitoring sensors', () {
      final device = PhysicalDevice.fromMap('SV-SW1-001', <String, dynamic>{
        'serialNumber': 'SN-001',
        'deviceType': 'switch',
        'hardwareModel': 'SV-SW-1G',
        'hardwareVersion': '1.0',
        'gangCount': 1,
        'claimStatus': 'unclaimed',
        'capabilities': <String, dynamic>{'relayControl': true},
        'gangSpecs': <String, dynamic>{
          'gang_1': <String, dynamic>{
            'gangNumber': 1,
            'hasRelay': true,
            'hasMonitoring': false,
          },
        },
      });
      expect(device.hasValidMetadata, isTrue);
      expect(device.capabilities.relayControl, isTrue);
      expect(device.capabilities.hasAnyMonitoring, isFalse);
      expect(device.capabilities.powerFactorMonitoring, isFalse);
    });

    test(
      'rejects unsupported deviceType, invalid claimStatus, gangCount 0, and duplicate gangNumber',
      () {
        final unknownType = PhysicalDevice.fromMap('SV-1', <String, dynamic>{
          'deviceType': 'thermostat',
          'gangCount': 1,
          'claimStatus': 'unclaimed',
          'gangSpecs': <String, dynamic>{
            'gang_1': <String, dynamic>{'gangNumber': 1},
          },
        });
        expect(unknownType.hasValidMetadata, isFalse);

        final badClaimStatus = PhysicalDevice.fromMap('SV-2', <String, dynamic>{
          'deviceType': 'switch',
          'gangCount': 1,
          'claimStatus': 'pending_unknown',
          'gangSpecs': <String, dynamic>{
            'gang_1': <String, dynamic>{'gangNumber': 1},
          },
        });
        expect(badClaimStatus.hasValidMetadata, isFalse);

        final zeroGangs = PhysicalDevice.fromMap('SV-3', <String, dynamic>{
          'deviceType': 'switch',
          'gangCount': 0,
          'claimStatus': 'unclaimed',
          'gangSpecs': <String, dynamic>{},
        });
        expect(zeroGangs.hasValidMetadata, isFalse);

        final dupGangNumber = PhysicalDevice.fromMap('SV-4', <String, dynamic>{
          'deviceType': 'switch',
          'gangCount': 2,
          'claimStatus': 'unclaimed',
          'gangSpecs': <String, dynamic>{
            'gang_1': <String, dynamic>{'gangNumber': 1, 'hasRelay': true},
            'gang_2': <String, dynamic>{'gangNumber': 1, 'hasRelay': true},
          },
        });
        expect(dupGangNumber.hasValidMetadata, isFalse);
      },
    );

    test(
      'validates capabilities accurately for partial CT-clamp vs PZEM sockets',
      () {
        final ctSocket = PhysicalDevice.fromMap('SV-CT-1', <String, dynamic>{
          'deviceType': 'socket',
          'gangCount': 1,
          'claimStatus': 'unclaimed',
          'capabilities': const DeviceCapabilities(
            relayControl: false,
            electricityMonitoring: true,
            voltageMonitoring: true,
            currentMonitoring: true,
            activePowerMonitoring: true,
            energyMonitoring: true,
            powerFactorMonitoring: false,
            frequencyMonitoring: false,
          ).toMap(),
          'gangSpecs': <String, dynamic>{
            'gang_1': <String, dynamic>{
              'gangNumber': 1,
              'hasRelay': false,
              'hasMonitoring': true,
              'sensorType': 'ct_clamp',
            },
          },
        });
        expect(ctSocket.hasValidMetadata, isTrue);
        expect(ctSocket.capabilities.relayControl, isFalse);
        expect(ctSocket.capabilities.powerFactorMonitoring, isFalse);
        expect(ctSocket.capabilities.frequencyMonitoring, isFalse);
      },
    );
  });
}
