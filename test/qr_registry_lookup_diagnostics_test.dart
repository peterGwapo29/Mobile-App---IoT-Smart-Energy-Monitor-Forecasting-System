import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myapp/models/physical_device_model.dart';
import 'package:myapp/models/qr_payload_model.dart';
import 'package:myapp/services/device_registry_service.dart';

void main() {
  Map<String, Object?> validDeviceMap() => <String, Object?>{
    'serialNumber': 'SV-OUT-000001',
    'deviceType': 'socket',
    'hardwareModel': 'ScaleVision-2G-Monitor',
    'hardwareVersion': '1.0',
    'gangCount': 2,
    'claimStatus': 'unclaimed',
    'capabilities': <String, Object?>{
      'relayControl': true,
      'electricityMonitoring': true,
    },
    'gangSpecs': <String, Object?>{
      'gang_1': <String, Object?>{
        'gangNumber': 1,
        'hasRelay': true,
        'hasMonitoring': true,
        'sensorType': 'pzem004t',
      },
      'gang_2': <String, Object?>{
        'gangNumber': 2,
        'hasRelay': true,
        'hasMonitoring': true,
        'sensorType': 'pzem004t',
      },
    },
  };

  group('Firebase Device Registry Lookup, Fallback & Error Classification', () {
    test(
      'falls back from Android .get() offline/unknown failure to .once() and succeeds without exposing claim tokens in logs',
      () async {
        final logs = <String>[];
        const secretToken = 'super_secret_claim_token_9876543210';
        final qrUri =
            'scalevision://claim?v=1&id=SV-SKT2-FALLBACK1&t=$secretToken&hint=socket';
        final parsed = QrPayload.parse(qrUri);

        final svc = DeviceRegistryService(
          firebaseEnabled: true,
          isAuthenticatedOverride: () => true,
          logOverride: logs.add,
          readGetOverride: (_) async {
            throw FirebaseException(
              plugin: 'firebase_database',
              code: 'unknown',
              message: 'Client is offline',
            );
          },
          readOnceOverride: (path) async {
            expect(path, 'device_registry/SV-SKT2-FALLBACK1');
            return validDeviceMap();
          },
        );

        final device = await svc.fetchPhysicalDevice(parsed.deviceId);
        expect(device.deviceId, 'SV-SKT2-FALLBACK1');
        expect(device.gangCount, 2);
        expect(device.claimStatus, DeviceClaimStatus.unclaimed);

        expect(
          logs.any((l) => l.contains('path=device_registry/SV-SKT2-FALLBACK1')),
          isTrue,
        );
        expect(logs.any((l) => l.contains('falling back to .once()')), isTrue);
        expect(logs.any((l) => l.contains('lookup success')), isTrue);
        for (final entry in logs) {
          expect(entry, isNot(contains(secretToken)));
          expect(entry, isNot(contains('scalevision://claim')));
        }
        svc.dispose();
      },
    );

    test(
      'falls back from .get() TimeoutException to .once() and succeeds',
      () async {
        final svc = DeviceRegistryService(
          firebaseEnabled: true,
          isAuthenticatedOverride: () => true,
          readGetOverride: (_) async => throw TimeoutException('get timed out'),
          readOnceOverride: (_) async => validDeviceMap(),
        );

        final device = await svc.fetchPhysicalDevice('SV-SKT2-TMO1');
        expect(device.deviceId, 'SV-SKT2-TMO1');
        svc.dispose();
      },
    );

    test(
      'rejects unauthenticated users immediately before querying registry',
      () async {
        var queried = false;
        final svc = DeviceRegistryService(
          firebaseEnabled: true,
          isAuthenticatedOverride: () => false,
          readGetOverride: (_) async {
            queried = true;
            return null;
          },
        );

        await expectLater(
          svc.fetchPhysicalDevice('SV-SKT2-UNAUTH'),
          throwsA(
            isA<DeviceRegistrationException>().having(
              (e) => e.code,
              'code',
              DeviceRegistrationErrorCode.unauthorized,
            ),
          ),
        );
        expect(queried, isFalse);
        svc.dispose();
      },
    );

    test(
      'accurately distinguishes permission-denied, permission_denied, timeout, network-error, and notFound',
      () async {
        // 1) permission-denied does NOT unnecessarily fall back and maps to permissionDenied
        var onceCalled = false;
        final permHyphen = DeviceRegistryService(
          firebaseEnabled: true,
          isAuthenticatedOverride: () => true,
          readGetOverride: (_) async => throw FirebaseException(
            plugin: 'firebase_database',
            code: 'permission-denied',
            message: 'Permission denied',
          ),
          readOnceOverride: (_) async {
            onceCalled = true;
            return null;
          },
        );
        await expectLater(
          permHyphen.fetchPhysicalDevice('SV-PERM-1'),
          throwsA(
            isA<DeviceRegistrationException>().having(
              (e) => e.code,
              'code',
              DeviceRegistrationErrorCode.permissionDenied,
            ),
          ),
        );
        expect(onceCalled, isFalse);
        permHyphen.dispose();

        // 2) permission_denied underscore variant also maps to permissionDenied
        final permUnderscore = DeviceRegistryService(
          firebaseEnabled: true,
          isAuthenticatedOverride: () => true,
          readGetOverride: (_) async => throw FirebaseException(
            plugin: 'firebase_database',
            code: 'permission_denied',
            message: 'Client does not have permission',
          ),
        );
        await expectLater(
          permUnderscore.fetchPhysicalDevice('SV-PERM-2'),
          throwsA(
            isA<DeviceRegistrationException>().having(
              (e) => e.code,
              'code',
              DeviceRegistrationErrorCode.permissionDenied,
            ),
          ),
        );
        permUnderscore.dispose();

        // 3) Timeout when both .get() and .once() time out -> timeout
        final timeoutSvc = DeviceRegistryService(
          firebaseEnabled: true,
          isAuthenticatedOverride: () => true,
          readGetOverride: (_) async => throw TimeoutException('get'),
          readOnceOverride: (_) async => throw TimeoutException('once'),
        );
        await expectLater(
          timeoutSvc.fetchPhysicalDevice('SV-TMO-BOTH'),
          throwsA(
            isA<DeviceRegistrationException>().having(
              (e) => e.code,
              'code',
              DeviceRegistrationErrorCode.timeout,
            ),
          ),
        );
        timeoutSvc.dispose();

        // 4) Offline/network failure when both .get() and .once() fail -> networkError
        final offlineSvc = DeviceRegistryService(
          firebaseEnabled: true,
          isAuthenticatedOverride: () => true,
          readGetOverride: (_) async => throw FirebaseException(
            plugin: 'firebase_database',
            code: 'network-error',
            message: 'Network error',
          ),
          readOnceOverride: (_) async => throw FirebaseException(
            plugin: 'firebase_database',
            code: 'unavailable',
            message: 'Service unavailable',
          ),
        );
        await expectLater(
          offlineSvc.fetchPhysicalDevice('SV-NET-ERR'),
          throwsA(
            isA<DeviceRegistrationException>().having(
              (e) => e.code,
              'code',
              DeviceRegistrationErrorCode.networkError,
            ),
          ),
        );
        offlineSvc.dispose();

        // 5) Missing node -> notFound
        final notFoundSvc = DeviceRegistryService(
          firebaseEnabled: true,
          isAuthenticatedOverride: () => true,
          readGetOverride: (_) async => null,
        );
        await expectLater(
          notFoundSvc.fetchPhysicalDevice('SV-MISSING-1'),
          throwsA(
            isA<DeviceRegistrationException>().having(
              (e) => e.code,
              'code',
              DeviceRegistrationErrorCode.notFound,
            ),
          ),
        );
        notFoundSvc.dispose();
      },
    );
  });
}
