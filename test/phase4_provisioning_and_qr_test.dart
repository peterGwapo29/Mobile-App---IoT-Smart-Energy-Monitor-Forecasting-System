import 'dart:async';
import 'dart:typed_data';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myapp/models/device_capabilities_model.dart';
import 'package:myapp/models/gang_model.dart';
import 'package:myapp/models/physical_device_model.dart';
import 'package:myapp/models/qr_payload_model.dart';
import 'package:myapp/services/admin_auth_service.dart';
import 'package:myapp/services/claim_token_hasher.dart';
import 'package:myapp/services/connectivity_service.dart';
import 'package:myapp/services/device_provisioning_service.dart';
import 'package:myapp/services/device_registry_service.dart';
import 'package:myapp/services/qr_label_exporter.dart';
import 'package:myapp/services/qr_payload_builder.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  DeviceCapabilities switchCaps() => const DeviceCapabilities(
    relayControl: true,
    electricityMonitoring: false,
  );

  DeviceCapabilities pzemSocketCaps() => const DeviceCapabilities(
    relayControl: true,
    electricityMonitoring: true,
    voltageMonitoring: true,
    currentMonitoring: true,
    activePowerMonitoring: true,
    energyMonitoring: true,
    powerFactorMonitoring: true,
    frequencyMonitoring: true,
  );

  Map<String, GangSpec> twoSwitchGangs() => const <String, GangSpec>{
    'gang_1': GangSpec(
      gangId: 'gang_1',
      gangNumber: 1,
      hasRelay: true,
      hasMonitoring: false,
      sensorType: GangSensorType.none,
    ),
    'gang_2': GangSpec(
      gangId: 'gang_2',
      gangNumber: 2,
      hasRelay: true,
      hasMonitoring: false,
      sensorType: GangSensorType.none,
    ),
  };

  Map<String, GangSpec> twoPzemSocketGangs() => const <String, GangSpec>{
    'gang_1': GangSpec(
      gangId: 'gang_1',
      gangNumber: 1,
      hasRelay: true,
      hasMonitoring: true,
      sensorType: GangSensorType.pzem004t,
    ),
    'gang_2': GangSpec(
      gangId: 'gang_2',
      gangNumber: 2,
      hasRelay: true,
      hasMonitoring: true,
      sensorType: GangSensorType.pzem004t,
    ),
  };

  group('Phase 4 Provisioning Service & Admin Security', () {
    test(
      'authorized admin provisions 2-gang switch and 2-gang PZEM socket atomically without exposing raw token in device map',
      () async {
        final writtenUpdates = <String, Object?>{};
        final existingDevices = <String>{};
        final existingSerials = <String>{};

        final adminAuth = AdminAuthService(
          firebaseEnabled: true,
          checkAdminOverride: () async => true,
          adminUidOverride: () => 'admin_uid_001',
        );
        final registry = DeviceRegistryService(firebaseEnabled: false);
        final connectivity = ConnectivityService(
          checkConnectivityOverride: () async => <ConnectivityResult>[
            ConnectivityResult.wifi,
          ],
          onConnectivityChangedOverride:
              const Stream<List<ConnectivityResult>>.empty(),
        );
        await connectivity.start();

        final provisioning = DeviceProvisioningService(
          adminAuth: adminAuth,
          registryService: registry,
          connectivity: connectivity,
          firebaseEnabled: true,
          deviceExistsOverride: (id) async => existingDevices.contains(id),
          serialExistsOverride: (s) async => existingSerials.contains(s),
          atomicProvisionUpdateOverride: (updates) async {
            writtenUpdates.addAll(updates);
            for (final key in updates.keys) {
              if (key.startsWith('device_registry/')) {
                existingDevices.add(key.split('/')[1]);
              }
              if (key.startsWith('device_serials/')) {
                existingSerials.add(key.split('/')[1]);
              }
            }
          },
        );

        final switchResult = await provisioning.provisionDevice(
          inventoryLabel: 'Batch A Switch',
          deviceType: ScaleDeviceType.switchDevice,
          hardwareModel: 'ScaleVision-2G',
          serialNumber: 'sn-sw-2026-001',
          gangCount: 2,
          firmwareVersion: '1.2.0',
          capabilities: switchCaps(),
          gangSpecs: twoSwitchGangs(),
        );

        expect(switchResult.device.deviceId, startsWith('SV-SW2-'));
        expect(switchResult.device.claimStatus, DeviceClaimStatus.unclaimed);
        expect(switchResult.device.gangCount, 2);
        expect(switchResult.device.provisionedBy, 'admin_uid_001');

        final parsedSwitchQr = QrPayload.parse(switchResult.claimQrUri);
        expect(parsedSwitchQr.deviceId, switchResult.device.deviceId);
        expect(parsedSwitchQr.claimToken.length, 64);

        final expectedHash = ClaimTokenHasher.hashToken(
          parsedSwitchQr.claimToken,
        );
        final regPath = 'device_registry/${switchResult.device.deviceId}';
        final secretPath = 'device_secrets/${switchResult.device.deviceId}';
        final secretMap = (writtenUpdates[secretPath] as Map)
            .cast<String, Object?>();
        expect(secretMap['claimTokenHash'], expectedHash);
        expect(secretMap['claimTokenRevoked'], isFalse);
        expect(
          writtenUpdates['device_serials/SN-SW-2026-001'],
          switchResult.device.deviceId,
        );

        // Plaintext claim token must never appear in registry map or toString().
        final regMap = (writtenUpdates[regPath] as Map).cast<String, Object?>();
        expect(regMap.toString(), isNot(contains(parsedSwitchQr.claimToken)));
        expect(
          switchResult.device.toMap().toString(),
          isNot(contains(parsedSwitchQr.claimToken)),
        );
        expect(
          switchResult.toString(),
          isNot(contains(parsedSwitchQr.claimToken)),
        );

        final socketResult = await provisioning.provisionDevice(
          inventoryLabel: 'Lab Bench Socket',
          deviceType: ScaleDeviceType.socket,
          hardwareModel: 'ScaleVision-Socket-2G-PZEM',
          serialNumber: 'SN-SKT-2026-002',
          gangCount: 2,
          capabilities: pzemSocketCaps(),
          gangSpecs: twoPzemSocketGangs(),
        );
        expect(socketResult.device.deviceId, startsWith('SV-SKT2-'));
        expect(socketResult.device.capabilities.relayControl, isFalse);
        expect(socketResult.device.capabilities.electricityMonitoring, isTrue);
        expect(socketResult.device.gangSpecs['gang_1']?.hasRelay, isFalse);
        expect(
          socketResult.device.gangSpecs['gang_1']?.sensorType,
          GangSensorType.pzem004t,
        );

        connectivity.dispose();
        registry.dispose();
      },
    );

    test(
      'rejects unauthorized users, offline admins, duplicate IDs/serials, and invalid metadata',
      () async {
        final registry = DeviceRegistryService(firebaseEnabled: false);
        final connCtrl = StreamController<List<ConnectivityResult>>.broadcast();
        final offlineConn = ConnectivityService(
          checkConnectivityOverride: () async => <ConnectivityResult>[
            ConnectivityResult.none,
          ],
          onConnectivityChangedOverride: connCtrl.stream,
        );
        await offlineConn.start();

        // 1) Non-admin user blocked by fail-closed AdminAuthService (demoIsAdmin defaults false).
        final nonAdminAuth = AdminAuthService(firebaseEnabled: false);
        final nonAdminProvisioning = DeviceProvisioningService(
          adminAuth: nonAdminAuth,
          registryService: registry,
          connectivity: offlineConn,
          firebaseEnabled: false,
        );

        await expectLater(
          nonAdminProvisioning.provisionDevice(
            inventoryLabel: 'Test',
            deviceType: ScaleDeviceType.switchDevice,
            hardwareModel: 'SV-2G',
            serialNumber: 'SN-UNAUTH-1',
            gangCount: 2,
            capabilities: switchCaps(),
            gangSpecs: twoSwitchGangs(),
          ),
          throwsA(
            isA<DeviceProvisioningException>().having(
              (e) => e.code,
              'code',
              DeviceProvisioningErrorCode.unauthorized,
            ),
          ),
        );

        // 2) Authorized admin offline in firebaseEnabled mode is blocked.
        final adminAuth = AdminAuthService(
          firebaseEnabled: true,
          checkAdminOverride: () async => true,
        );
        final offlineAdminService = DeviceProvisioningService(
          adminAuth: adminAuth,
          registryService: registry,
          connectivity: offlineConn,
          firebaseEnabled: true,
        );
        await expectLater(
          offlineAdminService.provisionDevice(
            inventoryLabel: 'Offline Test',
            deviceType: ScaleDeviceType.switchDevice,
            hardwareModel: 'SV-2G',
            serialNumber: 'SN-OFF-1',
            gangCount: 2,
            capabilities: switchCaps(),
            gangSpecs: twoSwitchGangs(),
          ),
          throwsA(
            isA<DeviceProvisioningException>().having(
              (e) => e.code,
              'code',
              DeviceProvisioningErrorCode.offlineNotAllowed,
            ),
          ),
        );

        // 3) Online admin demo mode: duplicate serial & duplicate customDeviceId & invalid gang specs.
        final onlineAdminAuth = AdminAuthService(
          firebaseEnabled: false,
          demoIsAdmin: true,
        );
        final onlineConn = ConnectivityService(
          checkConnectivityOverride: () async => <ConnectivityResult>[
            ConnectivityResult.wifi,
          ],
          onConnectivityChangedOverride:
              const Stream<List<ConnectivityResult>>.empty(),
        );
        await onlineConn.start();

        final demoProvisioning = DeviceProvisioningService(
          adminAuth: onlineAdminAuth,
          registryService: registry,
          connectivity: onlineConn,
          firebaseEnabled: false,
        );

        await demoProvisioning.provisionDevice(
          customDeviceId: 'SV-DUP-001',
          inventoryLabel: 'First Unit',
          deviceType: ScaleDeviceType.switchDevice,
          hardwareModel: 'SV-2G',
          serialNumber: 'sn-unique-01',
          gangCount: 2,
          capabilities: switchCaps(),
          gangSpecs: twoSwitchGangs(),
        );

        // Duplicate customDeviceId
        await expectLater(
          demoProvisioning.provisionDevice(
            customDeviceId: 'SV-DUP-001',
            inventoryLabel: 'Duplicate ID Unit',
            deviceType: ScaleDeviceType.switchDevice,
            hardwareModel: 'SV-2G',
            serialNumber: 'sn-unique-02',
            gangCount: 2,
            capabilities: switchCaps(),
            gangSpecs: twoSwitchGangs(),
          ),
          throwsA(
            isA<DeviceProvisioningException>().having(
              (e) => e.code,
              'code',
              DeviceProvisioningErrorCode.duplicateDeviceId,
            ),
          ),
        );

        // Duplicate normalized serial (case/whitespace variant)
        await expectLater(
          demoProvisioning.provisionDevice(
            inventoryLabel: 'Duplicate Serial Unit',
            deviceType: ScaleDeviceType.switchDevice,
            hardwareModel: 'SV-2G',
            serialNumber: '  SN-UNIQUE-01  ',
            gangCount: 2,
            capabilities: switchCaps(),
            gangSpecs: twoSwitchGangs(),
          ),
          throwsA(
            isA<DeviceProvisioningException>().having(
              (e) => e.code,
              'code',
              DeviceProvisioningErrorCode.duplicateSerialNumber,
            ),
          ),
        );

        // Invalid gangCount mismatch
        await expectLater(
          demoProvisioning.provisionDevice(
            inventoryLabel: 'Mismatch Unit',
            deviceType: ScaleDeviceType.switchDevice,
            hardwareModel: 'SV-2G',
            serialNumber: 'SN-MISMATCH-1',
            gangCount: 3,
            capabilities: switchCaps(),
            gangSpecs: twoSwitchGangs(),
          ),
          throwsA(
            isA<DeviceProvisioningException>().having(
              (e) => e.code,
              'code',
              DeviceProvisioningErrorCode.invalidInput,
            ),
          ),
        );

        offlineConn.dispose();
        onlineConn.dispose();
        await connCtrl.close();
        registry.dispose();
      },
    );
  });

  group('Phase 4 QR Payload Builder & Label Exporter', () {
    test(
      'builds exact Phase 3 URI and round-trips through QrPayload.parse',
      () {
        const deviceId = 'SV-SKT2-ALPHA_9';
        const token = 'abcdef0123456789abcdef0123456789';
        final uri = QrPayloadBuilder.buildClaimUri(
          deviceId: deviceId,
          claimToken: token,
          typeHint: ScaleDeviceType.socket,
        );

        expect(uri, startsWith('scalevision://claim?'));
        final parsed = QrPayload.parse(uri);
        expect(parsed.version, 1);
        expect(parsed.deviceId, deviceId);
        expect(parsed.claimToken, token);
        expect(parsed.typeHint, ScaleDeviceType.socket);
      },
    );

    test(
      'QrLabelExporter renders non-empty valid PNG bytes without crashing',
      () async {
        final exporter = QrLabelExporter();
        final device = PhysicalDevice(
          deviceId: 'SV-SW2-LBL01',
          serialNumber: 'SN-LBL-01',
          deviceType: ScaleDeviceType.switchDevice,
          hardwareModel: 'ScaleVision-2G',
          hardwareVersion: '1.0',
          gangCount: 2,
          claimStatus: DeviceClaimStatus.unclaimed,
          capabilities: switchCaps(),
          gangSpecs: twoSwitchGangs(),
        );
        final uri = QrPayloadBuilder.buildClaimUri(
          deviceId: device.deviceId,
          claimToken: '0123456789abcdef0123456789abcdef',
          typeHint: ScaleDeviceType.switchDevice,
        );

        final Uint8List bytes = await exporter.renderLabelPngBytes(
          device: device,
          claimQrUri: uri,
        );
        expect(bytes.length, greaterThan(100));
        // PNG magic bytes: 0x89 0x50 0x4E 0x47
        expect(bytes.sublist(0, 4), <int>[0x89, 0x50, 0x4E, 0x47]);
      },
    );
  });
}
