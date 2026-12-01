import 'package:flutter_test/flutter_test.dart';
import 'package:myapp/models/device_capabilities_model.dart';
import 'package:myapp/models/gang_model.dart';
import 'package:myapp/models/household_device_model.dart';
import 'package:myapp/models/physical_device_model.dart';
import 'package:myapp/models/qr_payload_model.dart';
import 'package:myapp/providers/device_provider.dart';
import 'package:myapp/services/auth_service.dart';
import 'package:myapp/services/device_registry_service.dart';
import 'package:myapp/services/relay_control_service.dart';
import 'package:myapp/services/room_service.dart';

void main() {
  group('QrPayload.parse', () {
    test('parses valid ScaleVision QR URI', () {
      final payload = QrPayload.parse(
        'scalevision://claim?v=1&id=SV-SW2-000142&t=9f4c2a8e7b1d6c0f3a5e8d2b4c7f1a9e&hint=switch',
      );
      expect(payload.version, 1);
      expect(payload.deviceId, 'SV-SW2-000142');
      expect(payload.claimToken, '9f4c2a8e7b1d6c0f3a5e8d2b4c7f1a9e');
      expect(payload.typeHint, ScaleDeviceType.switchDevice);
    });

    test('rejects invalid scheme', () {
      expect(
        () => QrPayload.parse('https://example.com/claim?v=1&id=SV-1&t=1234567890123456'),
        throwsA(
          isA<QrParseException>().having(
            (e) => e.code,
            'code',
            QrParseErrorCode.invalidScheme,
          ),
        ),
      );
    });

    test('rejects unsupported version', () {
      expect(
        () => QrPayload.parse(
          'scalevision://claim?v=99&id=SV-SW2-000142&t=9f4c2a8e7b1d6c0f',
        ),
        throwsA(
          isA<QrParseException>().having(
            (e) => e.code,
            'code',
            QrParseErrorCode.unsupportedVersion,
          ),
        ),
      );
    });

    test('rejects short or missing claim token', () {
      expect(
        () => QrPayload.parse('scalevision://claim?v=1&id=SV-SW2-000142&t=short'),
        throwsA(
          isA<QrParseException>().having(
            (e) => e.code,
            'code',
            QrParseErrorCode.missingClaimToken,
          ),
        ),
      );
    });
  });

  group('PhysicalDevice & Capability Models', () {
    test('parses 3-gang switch and validates metadata', () {
      final device = PhysicalDevice.fromMap('SV-SW3-001', <String, dynamic>{
        'serialNumber': 'SN-SW3-001',
        'deviceType': 'switch',
        'hardwareModel': 'SV-SW-3G',
        'hardwareVersion': '1.0',
        'gangCount': 3,
        'claimStatus': 'unclaimed',
        'capabilities': <String, dynamic>{'relayControl': true},
        'gangSpecs': <String, dynamic>{
          'gang_2': <String, dynamic>{'gangNumber': 2, 'hasRelay': true, 'hasMonitoring': false},
          'gang_1': <String, dynamic>{'gangNumber': 1, 'hasRelay': true, 'hasMonitoring': false},
          'gang_3': <String, dynamic>{'gangNumber': 3, 'hasRelay': true, 'hasMonitoring': false},
        },
      });

      expect(device.hasValidMetadata, isTrue);
      expect(device.isUnclaimed, isTrue);
      expect(device.capabilities.relayControl, isTrue);
      expect(device.capabilities.hasAnyMonitoring, isFalse);
      expect(device.orderedGangSpecs.map((g) => g.gangNumber).toList(), [1, 2, 3]);
    });

    test('flags mismatched gangCount vs gangSpecs as invalid metadata', () {
      final broken = PhysicalDevice.fromMap('SV-BAD-001', <String, dynamic>{
        'deviceType': 'switch',
        'gangCount': 3,
        'claimStatus': 'unclaimed',
        'gangSpecs': <String, dynamic>{
          'gang_1': <String, dynamic>{'gangNumber': 1, 'hasRelay': true, 'hasMonitoring': false},
        },
      });
      expect(broken.hasValidMetadata, isFalse);
    });

    test('parses 2-gang PZEM monitoring socket and merges runtime view', () {
      final physical = PhysicalDevice.fromMap('SV-SKT2-001', <String, dynamic>{
        'serialNumber': 'SN-SKT2-001',
        'deviceType': 'socket',
        'hardwareModel': 'SV-SKT-2G-PZEM',
        'hardwareVersion': '1.0',
        'gangCount': 2,
        'claimStatus': 'claimed',
        'ownerHouseId': 'house_1',
        'capabilities': const DeviceCapabilities(
          relayControl: true,
          electricityMonitoring: true,
          voltageMonitoring: true,
          currentMonitoring: true,
          activePowerMonitoring: true,
          energyMonitoring: true,
          powerFactorMonitoring: true,
          frequencyMonitoring: true,
        ).toMap(),
        'gangSpecs': <String, dynamic>{
          'gang_1': <String, dynamic>{
            'gangNumber': 1,
            'hasRelay': true,
            'hasMonitoring': true,
            'sensorType': 'pzem004t',
            'sensorChannel': 'pzem_1',
          },
          'gang_2': <String, dynamic>{
            'gangNumber': 2,
            'hasRelay': true,
            'hasMonitoring': true,
            'sensorType': 'pzem004t',
            'sensorChannel': 'pzem_2',
          },
        },
      });

      final runtime = DeviceRuntime.fromMap('SV-SKT2-001', <String, dynamic>{
        'online': true,
        'lastSeen': 1764582505000,
        'firmwareVersion': '2.0.0',
        'gangs': <String, dynamic>{
          'gang_1': <String, dynamic>{
            'relayCmd': true,
            'relayState': true,
            'telemetry': <String, dynamic>{
              'voltage': 220.4,
              'current': 1.42,
              'powerWatts': 304.2,
              'energyKwh': 1.42,
              'powerFactor': 0.97,
              'frequency': 60.0,
            },
          },
          'gang_2': <String, dynamic>{
            'relayCmd': true,
            'relayState': false,
          },
        },
      });

      final assignment = HouseholdDevice.fromMap('SV-SKT2-001', <String, dynamic>{
        'customName': 'Kitchen Socket',
        'roomId': 'room_kitchen',
        'registeredAt': 1764581000000,
        'gangs': <String, dynamic>{
          'gang_1': <String, dynamic>{'customName': 'Refrigerator'},
          'gang_2': <String, dynamic>{'customName': 'Rice Cooker'},
        },
      });

      final view = RegisteredDeviceView(
        assignment: assignment,
        physical: physical,
        runtime: runtime,
      );

      expect(view.isOnline, isTrue);
      expect(view.gangs.length, 2);
      expect(view.gangs[0].displayName, 'Refrigerator');
      expect(view.gangs[0].telemetry?.powerFactor, 0.97);
      expect(view.gangs[0].isPendingConfirmation, isFalse);
      expect(view.gangs[1].isPendingConfirmation, isTrue);
      expect(view.totalPowerWatts, closeTo(304.2, 0.001));
    });
  });

  group('RelayControlService Path Routing', () {
    test('routes to legacyRelayPath when provided', () {
      final path = RelayControlService.resolveRelayCommandPath(
        deviceId: 'SV-SW2-DEMO01',
        gangId: 'gang_1',
        legacyRelayPath: 'switches/switch_gang_1/relayCmd',
      );
      expect(path, 'switches/switch_gang_1/relayCmd');
    });

    test('strips leading slash on legacyRelayPath', () {
      final path = RelayControlService.resolveRelayCommandPath(
        deviceId: 'SV-SW2-DEMO01',
        gangId: 'gang_2',
        legacyRelayPath: '/switches/switch_gang_2/relayCmd',
      );
      expect(path, 'switches/switch_gang_2/relayCmd');
    });

    test('routes to canonical device_runtime path when no legacy path', () {
      final path = RelayControlService.resolveRelayCommandPath(
        deviceId: 'SV-SW3-009',
        gangId: 'gang_3',
      );
      expect(path, 'device_runtime/SV-SW3-009/gangs/gang_3/relayCmd');
    });
  });

  group('DeviceProvider Demo End-to-End', () {
    test('attaches, looks up unclaimed QR, claims, toggles relay, and unregisters', () async {
      final auth = AuthService(firebaseEnabled: false);
      final registry = DeviceRegistryService(firebaseEnabled: false);
      final relay = RelayControlService(firebaseEnabled: false);
      final rooms = RoomService(firebaseEnabled: false);
      final provider = DeviceProvider(
        authService: auth,
        registryService: registry,
        relayService: relay,
        roomService: rooms,
      );

      provider.attach();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(provider.devices.length, 1);
      expect(provider.devices.first.deviceId, 'SV-SW2-DEMO01');
      expect(provider.rooms.length, 2);

      // Lookup unclaimed demo socket via QR URI.
      final lookup = await provider.lookupDeviceForQr(
        'scalevision://claim?v=1&id=SV-SKT2-DEMO02&t=0123456789abcdef0123456789abcdef&hint=socket',
      );
      expect(lookup.physicalDevice.gangCount, 2);
      expect(lookup.physicalDevice.deviceType, ScaleDeviceType.socket);

      // Claim and register it.
      await provider.registerDevice(
        device: lookup.physicalDevice,
        customName: 'Kitchen Smart Socket',
        roomId: 'room_kitchen',
        gangs: const <String, GangConfig>{
          'gang_1': GangConfig(gangId: 'gang_1', customName: 'Fridge'),
          'gang_2': GangConfig(gangId: 'gang_2', customName: 'Kettle'),
        },
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(provider.devices.length, 2);
      expect(provider.deviceById('SV-SKT2-DEMO02')?.displayName, 'Kitchen Smart Socket');

      // Re-scanning same device should throw alreadyClaimedBySelf.
      expect(
        () => provider.lookupDeviceForQr(
          'scalevision://claim?v=1&id=SV-SKT2-DEMO02&t=0123456789abcdef0123456789abcdef',
        ),
        throwsA(
          isA<DeviceRegistrationException>().having(
            (e) => e.code,
            'code',
            DeviceRegistrationErrorCode.alreadyClaimedBySelf,
          ),
        ),
      );

      // Toggle relay via legacy path adapter on demo switch.
      final relayStreamValues = <bool>[];
      final sub = relay
          .watchGangRelayCommand(
            deviceId: 'SV-SW2-DEMO01',
            gangId: 'gang_1',
            legacyRelayPath: 'switches/switch_gang_1/relayCmd',
          )
          .listen(relayStreamValues.add);

      await provider.toggleGangRelay(
        deviceId: 'SV-SW2-DEMO01',
        gangId: 'gang_1',
        state: true,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(relayStreamValues.last, isTrue);

      // Unregister socket and verify it is released.
      await provider.unregisterDevice('SV-SKT2-DEMO02');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(provider.devices.length, 1);

      await sub.cancel();
      provider.dispose();
      registry.dispose();
      relay.dispose();
      rooms.dispose();
    });
  });
}
