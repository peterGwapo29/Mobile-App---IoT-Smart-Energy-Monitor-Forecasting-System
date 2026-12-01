import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myapp/data/local_database.dart';
import 'package:myapp/data/local_device_dao.dart';
import 'package:myapp/data/offline_device_repository.dart';
import 'package:myapp/models/gang_model.dart';
import 'package:myapp/models/household_device_model.dart';
import 'package:myapp/models/physical_device_model.dart';
import 'package:myapp/models/relay_command_model.dart';
import 'package:myapp/models/voice_command_models.dart';
import 'package:myapp/providers/device_provider.dart';
import 'package:myapp/screens/registration/device_setup_screen.dart';
import 'package:myapp/screens/tabs/devices_screen.dart';
import 'package:myapp/services/auth_service.dart';
import 'package:myapp/services/claim_token_hasher.dart';
import 'package:myapp/services/connectivity_service.dart';
import 'package:myapp/services/device_capability_resolver.dart';
import 'package:myapp/services/device_registry_service.dart';
import 'package:myapp/services/relay_control_service.dart';
import 'package:myapp/services/room_service.dart';
import 'package:myapp/services/sync_manager.dart';
import 'package:myapp/services/voice_command_interpreter.dart';
import 'package:myapp/services/voice_speech_service.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues(<String, Object>{});
    sqfliteFfiInit();
  });

  PhysicalDevice buildThreeGangSwitch({
    String deviceId = 'SV-SW3-VOICE1',
    String title = 'Bedroom Lights',
    DeviceClaimStatus status = DeviceClaimStatus.claimed,
    String? ownerHouseId = 'house_demo',
  }) {
    return PhysicalDevice(
      deviceId: deviceId,
      serialNumber: 'SV-SW-001',
      deviceType: ScaleDeviceType.switchDevice,
      hardwareModel: 'ScaleVision 3G Switch',
      hardwareVersion: '1.0',
      inventoryLabel: title,
      gangCount: 3,
      claimStatus: status,
      ownerHouseId: ownerHouseId,
      capabilities: DeviceCapabilityResolver.resolveCapabilities(
        ScaleDeviceType.switchDevice,
      ),
      gangSpecs: const <String, GangSpec>{
        'gang_1': GangSpec(
          gangId: 'gang_1',
          gangNumber: 1,
          hasRelay: true,
          hasMonitoring: true,
          sensorType: GangSensorType.pzem004t,
          monitoringSerialNumber: 'PZEM-101',
        ),
        'gang_2': GangSpec(
          gangId: 'gang_2',
          gangNumber: 2,
          hasRelay: true,
          hasMonitoring: true,
          sensorType: GangSensorType.pzem004t,
          monitoringSerialNumber: 'PZEM-102',
        ),
        'gang_3': GangSpec(
          gangId: 'gang_3',
          gangNumber: 3,
          hasRelay: true,
          hasMonitoring: true,
          sensorType: GangSensorType.pzem004t,
          monitoringSerialNumber: 'PZEM-103',
        ),
      },
    );
  }

  PhysicalDevice buildTwoGangSocket({
    String deviceId = 'SV-SKT2-VOICE0',
    DeviceClaimStatus status = DeviceClaimStatus.unclaimed,
    String? ownerHouseId,
  }) {
    return PhysicalDevice(
      deviceId: deviceId,
      serialNumber: 'SV-SKT-001',
      deviceType: ScaleDeviceType.socket,
      hardwareModel: 'ScaleVision 2G Socket',
      hardwareVersion: '1.0',
      inventoryLabel: 'Kitchen Socket',
      gangCount: 2,
      claimStatus: status,
      ownerHouseId: ownerHouseId,
      capabilities: DeviceCapabilityResolver.resolveCapabilities(
        ScaleDeviceType.socket,
      ),
      gangSpecs: const <String, GangSpec>{
        'gang_1': GangSpec(
          gangId: 'gang_1',
          gangNumber: 1,
          hasRelay: false,
          hasMonitoring: true,
          sensorType: GangSensorType.pzem004t,
          monitoringSerialNumber: 'PZEM-S-01',
        ),
        'gang_2': GangSpec(
          gangId: 'gang_2',
          gangNumber: 2,
          hasRelay: false,
          hasMonitoring: true,
          sensorType: GangSensorType.pzem004t,
          monitoringSerialNumber: 'PZEM-S-02',
        ),
      },
    );
  }

  RegisteredDeviceView buildSwitchView({
    String deviceId = 'SV-SW3-VOICE1',
    bool voiceEnabled = true,
    Map<String, String> labels = const <String, String>{
      'gang_1': 'Kitchen',
      'gang_2': 'Outside',
      'gang_3': 'Living Room',
    },
    DeviceRuntime? runtime,
  }) {
    final physical = buildThreeGangSwitch(deviceId: deviceId);
    final assignment = HouseholdDevice(
      deviceId: deviceId,
      customName: 'Bedroom Lights',
      roomId: 'room_1',
      registeredAt: 1000,
      voiceCommandsEnabled: voiceEnabled,
      gangs: <String, GangConfig>{
        for (final entry in labels.entries)
          entry.key: GangConfig(gangId: entry.key, customName: entry.value),
      },
    );
    return RegisteredDeviceView(
      assignment: assignment,
      physical: physical,
      runtime: runtime,
    );
  }

  group('Registration Form Voice Command Configuration', () {
    testWidgets(
      'Switch QR shows Voice Commands defaulting ON, supports disabling; Socket QR hides section and forces false',
      (WidgetTester tester) async {
        final auth = AuthService(firebaseEnabled: false);
        final registry = DeviceRegistryService(firebaseEnabled: false);
        final relay = RelayControlService(firebaseEnabled: false);
        final rooms = RoomService(firebaseEnabled: false);

        final unclaimedSwitchA = buildThreeGangSwitch(
          deviceId: 'SV-SW3-REG-OFF',
          status: DeviceClaimStatus.unclaimed,
          ownerHouseId: null,
        ).copyWith(serialNumber: 'SN-REG-A');
        final unclaimedSwitchB = buildThreeGangSwitch(
          deviceId: 'SV-SW3-REG-ON',
          status: DeviceClaimStatus.unclaimed,
          ownerHouseId: null,
        ).copyWith(serialNumber: 'SN-REG-B');
        final unclaimedSocket = buildTwoGangSocket(
          deviceId: 'SV-SKT2-REG-NO',
          status: DeviceClaimStatus.unclaimed,
        );

        registry.registerDemoProvisionedDevice(
          device: unclaimedSwitchA,
          claimTokenHash: ClaimTokenHasher.hashToken('tok_a'),
          normalizedSerial: 'SN-REG-A',
        );
        registry.registerDemoProvisionedDevice(
          device: unclaimedSwitchB,
          claimTokenHash: ClaimTokenHasher.hashToken('tok_b'),
          normalizedSerial: 'SN-REG-B',
        );
        registry.registerDemoProvisionedDevice(
          device: unclaimedSocket,
          claimTokenHash: ClaimTokenHasher.hashToken('tok_c'),
          normalizedSerial: 'SV-SKT-001',
        );

        final provider = DeviceProvider(
          authService: auth,
          registryService: registry,
          relayService: relay,
          roomService: rooms,
        );
        provider.attach();
        await tester.pump(const Duration(milliseconds: 20));

        // 1) Switch QR -> section visible, toggle defaults ON -> user disables it -> persisted false
        await tester.pumpWidget(
          ChangeNotifierProvider<DeviceProvider>.value(
            value: provider,
            child: MaterialApp(
              key: const ValueKey('app_a'),
              home: DeviceSetupScreen(
                device: unclaimedSwitchA,
                claimTokenHash: ClaimTokenHasher.hashToken('tok_a'),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final toggleFinder = find.byKey(
          const ValueKey('setup_voice_commands_toggle'),
        );
        expect(toggleFinder, findsOneWidget);
        expect(tester.widget<SwitchListTile>(toggleFinder).value, isTrue);

        await tester.ensureVisible(toggleFinder);
        await tester.tap(toggleFinder);
        await tester.pumpAndSettle();
        expect(tester.widget<SwitchListTile>(toggleFinder).value, isFalse);

        final confirmBtn = find.text('Confirm Registration');
        await tester.ensureVisible(confirmBtn);
        await tester.tap(confirmBtn);
        await tester.pumpAndSettle();

        expect(
          provider
              .deviceById('SV-SW3-REG-OFF')
              ?.assignment
              .voiceCommandsEnabled,
          isFalse,
        );

        // 2) Switch QR with default ON -> persisted true
        await tester.pumpWidget(
          ChangeNotifierProvider<DeviceProvider>.value(
            value: provider,
            child: MaterialApp(
              key: const ValueKey('app_b'),
              home: DeviceSetupScreen(
                device: unclaimedSwitchB,
                claimTokenHash: ClaimTokenHasher.hashToken('tok_b'),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final confirmBtn2 = find.text('Confirm Registration');
        await tester.ensureVisible(confirmBtn2);
        await tester.tap(confirmBtn2);
        await tester.pumpAndSettle();

        expect(
          provider.deviceById('SV-SW3-REG-ON')?.assignment.voiceCommandsEnabled,
          isTrue,
        );

        // 3) Socket QR -> section hidden, persisted false
        await tester.pumpWidget(
          ChangeNotifierProvider<DeviceProvider>.value(
            value: provider,
            child: MaterialApp(
              key: const ValueKey('app_c'),
              home: DeviceSetupScreen(
                device: unclaimedSocket,
                claimTokenHash: ClaimTokenHasher.hashToken('tok_c'),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('setup_voice_commands_toggle')),
          findsNothing,
        );
        expect(find.text('Enable Voice Commands'), findsNothing);

        final confirmBtn3 = find.text('Confirm Registration');
        await tester.ensureVisible(confirmBtn3);
        await tester.tap(confirmBtn3);
        await tester.pumpAndSettle();

        expect(
          provider
              .deviceById('SV-SKT2-REG-NO')
              ?.assignment
              .voiceCommandsEnabled,
          isFalse,
        );

        provider.dispose();
        registry.dispose();
        relay.dispose();
        rooms.dispose();
      },
    );
  });

  group('Speech Recognition Wrapper', () {
    test(
      'handles permission granted, denied, unavailable, empty, timeout, cancellation, error, and retry cleanly',
      () async {
        // 1) Permission granted + successful completion
        final okSvc = VoiceSpeechService(
          initializeOverride: ({onStatus, onError}) async => true,
          listenOverride:
              ({
                required onResult,
                required listenFor,
                required pauseFor,
                required localeId,
              }) async {
                onResult('Turn on kitchen', false);
                onResult('Turn on kitchen lights', true);
              },
        );
        final updates = <VoiceSpeechState>[];
        final okRes = await okSvc.startListening(onUpdate: updates.add);
        expect(okRes.status, VoiceSpeechStatus.completed);
        expect(okRes.finalText, 'Turn on kitchen lights');
        okSvc.dispose();

        // 2) Permission denied
        final deniedSvc = VoiceSpeechService(
          initializeOverride: ({onStatus, onError}) async => false,
          hasPermissionOverride: () async => false,
        );
        final deniedRes = await deniedSvc.startListening(onUpdate: (_) {});
        expect(deniedRes.status, VoiceSpeechStatus.permissionDenied);
        deniedSvc.dispose();

        // 3) Speech recognition unavailable
        final unavailSvc = VoiceSpeechService(
          initializeOverride: ({onStatus, onError}) async => false,
          hasPermissionOverride: () async => true,
        );
        final unavailRes = await unavailSvc.startListening(onUpdate: (_) {});
        expect(unavailRes.status, VoiceSpeechStatus.unavailable);
        unavailSvc.dispose();

        // 4) Empty text -> timeout
        final emptySvc = VoiceSpeechService(
          initializeOverride: ({onStatus, onError}) async => true,
          listenOverride:
              ({
                required onResult,
                required listenFor,
                required pauseFor,
                required localeId,
              }) async {
                onResult('   ', true);
              },
        );
        final emptyRes = await emptySvc.startListening(onUpdate: (_) {});
        expect(emptyRes.status, VoiceSpeechStatus.timeout);
        emptySvc.dispose();

        // 5) Timeout when platform never completes within listenFor window
        final tmoSvc = VoiceSpeechService(
          initializeOverride: ({onStatus, onError}) async => true,
          listenOverride:
              ({
                required onResult,
                required listenFor,
                required pauseFor,
                required localeId,
              }) async {},
        );
        final tmoRes = await tmoSvc.startListening(
          onUpdate: (_) {},
          listenFor: const Duration(milliseconds: 20),
          pauseFor: const Duration(milliseconds: 10),
        );
        expect(tmoRes.status, VoiceSpeechStatus.timeout);
        tmoSvc.dispose();

        // 6) Cancel listening
        final cancelSvc = VoiceSpeechService(
          initializeOverride: ({onStatus, onError}) async => true,
          listenOverride:
              ({
                required onResult,
                required listenFor,
                required pauseFor,
                required localeId,
              }) async {},
          cancelOverride: () async {},
        );
        final futureCancel = cancelSvc.startListening(
          onUpdate: (_) {},
          listenFor: const Duration(seconds: 5),
        );
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await cancelSvc.cancelListening();
        final cancelRes = await futureCancel;
        expect(cancelRes.status, VoiceSpeechStatus.cancelled);
        cancelSvc.dispose();

        // 7) Recognition error followed by successful retry
        var callCount = 0;
        void Function(String, bool)? capturedOnError;
        final errThenRetrySvc = VoiceSpeechService(
          initializeOverride: ({onStatus, onError}) async {
            capturedOnError = onError;
            return true;
          },
          listenOverride:
              ({
                required onResult,
                required listenFor,
                required pauseFor,
                required localeId,
              }) async {
                callCount++;
                if (callCount == 1) {
                  capturedOnError?.call('error_network', true);
                } else {
                  onResult('Turn off all lights', true);
                }
              },
        );
        final errRes = await errThenRetrySvc.startListening(onUpdate: (_) {});
        expect(errRes.status, VoiceSpeechStatus.error);
        final retryRes = await errThenRetrySvc.startListening(onUpdate: (_) {});
        expect(retryRes.status, VoiceSpeechStatus.completed);
        expect(retryRes.finalText, 'Turn off all lights');
        errThenRetrySvc.dispose();
      },
    );
  });

  group('Local Rule-Based Voice Command Interpreter', () {
    test(
      'matches individual gangs, all-gang commands, aliases, renamed labels, and rejects unknown/ambiguous/invalid commands',
      () {
        final view = buildSwitchView();

        final c1 = VoiceCommandInterpreter.interpret(
          rawText: 'Turn on kitchen lights.',
          device: view,
        );
        expect(c1.isExecutable, isTrue);
        expect(c1.action, VoiceAction.on);
        expect(c1.targets.single.gangId, 'gang_1');

        final c2 = VoiceCommandInterpreter.interpret(
          rawText: 'Turn off kitchen lights',
          device: view,
        );
        expect(c2.isExecutable, isTrue);
        expect(c2.action, VoiceAction.off);
        expect(c2.targets.single.gangId, 'gang_1');

        final c3 = VoiceCommandInterpreter.interpret(
          rawText: 'Kitchen lights on',
          device: view,
        );
        expect(c3.action, VoiceAction.on);
        expect(c3.targets.single.gangId, 'gang_1');

        final c4 = VoiceCommandInterpreter.interpret(
          rawText: 'Switch off outside',
          device: view,
        );
        expect(c4.action, VoiceAction.off);
        expect(c4.targets.single.gangId, 'gang_2');

        final c5 = VoiceCommandInterpreter.interpret(
          rawText: 'Turn on outside',
          device: view,
        );
        expect(c5.action, VoiceAction.on);
        expect(c5.targets.single.gangId, 'gang_2');

        final c6 = VoiceCommandInterpreter.interpret(
          rawText: 'Turn off living room lights',
          device: view,
        );
        expect(c6.action, VoiceAction.off);
        expect(c6.targets.single.gangId, 'gang_3');

        // Built-in aliases: sala -> Living Room, kusina -> Kitchen
        final aliasSala = VoiceCommandInterpreter.interpret(
          rawText: 'Turn on sala lights',
          device: view,
        );
        expect(aliasSala.action, VoiceAction.on);
        expect(aliasSala.targets.single.gangId, 'gang_3');

        final aliasKusina = VoiceCommandInterpreter.interpret(
          rawText: 'Turn off kusina',
          device: view,
        );
        expect(aliasKusina.action, VoiceAction.off);
        expect(aliasKusina.targets.single.gangId, 'gang_1');

        // All-gang ON / OFF
        final allOn = VoiceCommandInterpreter.interpret(
          rawText: 'Turn on all lights',
          device: view,
        );
        expect(allOn.status, VoiceCommandParseStatus.matchedAll);
        expect(allOn.action, VoiceAction.on);
        expect(allOn.targets.map((t) => t.gangId).toList(), <String>[
          'gang_1',
          'gang_2',
          'gang_3',
        ]);

        final allOff = VoiceCommandInterpreter.interpret(
          rawText: 'Turn off all lights',
          device: view,
        );
        expect(allOff.status, VoiceCommandParseStatus.matchedAll);
        expect(allOff.action, VoiceAction.off);
        expect(allOff.targets.length, 3);

        // Renaming a gang label immediately updates matching.
        final renamed = buildSwitchView(
          labels: const <String, String>{
            'gang_1': 'Dining',
            'gang_2': 'Garage',
            'gang_3': 'Living Room',
          },
        );
        expect(
          VoiceCommandInterpreter.interpret(
            rawText: 'Turn on dining lights',
            device: renamed,
          ).targets.single.gangId,
          'gang_1',
        );
        expect(
          VoiceCommandInterpreter.interpret(
            rawText: 'Turn on kitchen lights',
            device: renamed,
          ).status,
          VoiceCommandParseStatus.unknownTarget,
        );

        // Invalid action & unknown target
        expect(
          VoiceCommandInterpreter.interpret(
            rawText: 'kitchen lights',
            device: view,
          ).status,
          VoiceCommandParseStatus.invalidAction,
        );
        expect(
          VoiceCommandInterpreter.interpret(
            rawText: 'Turn on balcony lights',
            device: view,
          ).status,
          VoiceCommandParseStatus.unknownTarget,
        );

        // Ambiguous target (two gangs matching "sala"/"living room" alias)
        final ambiguousDevice = buildSwitchView(
          labels: const <String, String>{
            'gang_1': 'Living Room',
            'gang_2': 'Sala',
            'gang_3': 'Outside',
          },
        );
        expect(
          VoiceCommandInterpreter.interpret(
            rawText: 'Turn on sala lights',
            device: ambiguousDevice,
          ).status,
          VoiceCommandParseStatus.ambiguous,
        );
      },
    );
  });

  group('Relay Integration, Offline Support, Security & SQLite v5 Logging', () {
    test(
      'executes voice commands via DeviceProvider -> RelayControlService, queues offline, rejects sockets/disabled/unauthorized, reports partial failures, and records VOICE_COMMAND_LOGS & CONTROL_LOGS',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('sv_voice_db_');
        final localDb = LocalDatabase(
          databaseFactoryOverride: databaseFactoryFfi,
          databasePathOverride: p.join(tempDir.path, 'voice_test.db'),
        );
        expect(await localDb.initialize(), isTrue);
        final dao = LocalDeviceDao(localDb);

        var connResults = <ConnectivityResult>[ConnectivityResult.wifi];
        final connCtrl = StreamController<List<ConnectivityResult>>.broadcast();
        final conn = ConnectivityService(
          checkConnectivityOverride: () async => connResults,
          onConnectivityChangedOverride: connCtrl.stream,
        );
        await conn.start();

        final sentCommands = <RelayCommand>[];
        var failGang2 = false;
        final registry = DeviceRegistryService(firebaseEnabled: true);
        final roomSvc = RoomService(firebaseEnabled: true);
        final relay = RelayControlService(
          firebaseEnabled: true,
          setRelayOverride: (path, state) async {
            if (failGang2 && path.contains('gang_2')) {
              throw Exception('Relay channel 2 offline');
            }
          },
        );
        final syncManager = SyncManager(
          dao: dao,
          connectivity: conn,
          registryService: registry,
          roomService: roomSvc,
          relayService: relay,
          firebaseEnabled: true,
        );
        await syncManager.initialize();

        final repo = OfflineDeviceRepository(
          dao: dao,
          registryService: registry,
          roomService: roomSvc,
          connectivity: conn,
          syncManager: syncManager,
          relayService: relay,
          firebaseEnabled: true,
          watchRoomsRemoteOverride: (_) => const Stream.empty(),
          watchHouseholdDevicesRemoteOverride: (_) => const Stream.empty(),
          watchPhysicalDeviceRemoteOverride: (_) => const Stream.empty(),
          watchDeviceRuntimeRemoteOverride: (_) => const Stream.empty(),
          executeRelayRemoteOverride: (cmd) async {
            if (failGang2 && cmd.gangId == 'gang_2') {
              throw Exception('Relay channel 2 offline');
            }
            sentCommands.add(cmd);
          },
        );

        final sw = buildThreeGangSwitch(
          deviceId: 'SV-SW3-LIVE1',
          ownerHouseId: 'house_demo',
        );
        await dao.upsertPhysicalDevice(sw, syncedAt: 100);
        await dao.upsertHouseholdDevice(
          'house_demo',
          const HouseholdDevice(
            deviceId: 'SV-SW3-LIVE1',
            customName: 'Main Switch',
            registeredAt: 100,
            voiceCommandsEnabled: true,
            gangs: <String, GangConfig>{
              'gang_1': GangConfig(gangId: 'gang_1', customName: 'Kitchen'),
              'gang_2': GangConfig(gangId: 'gang_2', customName: 'Outside'),
              'gang_3': GangConfig(gangId: 'gang_3', customName: 'Living Room'),
            },
          ),
          syncedAt: 100,
        );

        // Tampered Socket claiming voiceCommandsEnabled == true must still be rejected.
        final skt = buildTwoGangSocket(
          deviceId: 'SV-SKT2-TAMPER',
          status: DeviceClaimStatus.claimed,
          ownerHouseId: 'house_demo',
        );
        await dao.upsertPhysicalDevice(skt, syncedAt: 100);
        await dao.upsertHouseholdDevice(
          'house_demo',
          const HouseholdDevice(
            deviceId: 'SV-SKT2-TAMPER',
            customName: 'Tampered Socket',
            registeredAt: 100,
            voiceCommandsEnabled: true,
            gangs: <String, GangConfig>{
              'gang_1': GangConfig(gangId: 'gang_1', customName: 'Kitchen'),
              'gang_2': GangConfig(gangId: 'gang_2', customName: 'Outside'),
            },
          ),
          syncedAt: 100,
        );

        // Switch with voice disabled must reject voice relay commands.
        final disabledSw = buildThreeGangSwitch(
          deviceId: 'SV-SW3-DISABLED',
          ownerHouseId: 'house_demo',
        );
        await dao.upsertPhysicalDevice(disabledSw, syncedAt: 100);
        await dao.upsertHouseholdDevice(
          'house_demo',
          const HouseholdDevice(
            deviceId: 'SV-SW3-DISABLED',
            customName: 'Disabled Voice Switch',
            registeredAt: 100,
            voiceCommandsEnabled: false,
            gangs: <String, GangConfig>{
              'gang_1': GangConfig(gangId: 'gang_1', customName: 'Kitchen'),
              'gang_2': GangConfig(gangId: 'gang_2', customName: 'Outside'),
              'gang_3': GangConfig(gangId: 'gang_3', customName: 'Living Room'),
            },
          ),
          syncedAt: 100,
        );

        final auth = AuthService(firebaseEnabled: false);
        final provider = DeviceProvider(
          authService: auth,
          registryService: registry,
          relayService: relay,
          roomService: roomSvc,
          repository: repo,
        );
        provider.attach();
        for (
          var i = 0;
          i < 40 && provider.deviceById('SV-SW3-LIVE1')?.physical == null;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 15));
        }

        // 1) Valid voice command targets exact gang_1 & logs without fabricated hardware confirmation.
        final res1 = await provider.executeVoiceCommand(
          deviceId: 'SV-SW3-LIVE1',
          recognizedText: 'Turn on kitchen lights',
        );
        expect(res1.allSucceeded, isTrue);
        expect(sentCommands.length, 1);
        expect(sentCommands.single.gangId, 'gang_1');
        expect(sentCommands.single.desiredState, isTrue);
        expect(sentCommands.single.commandSource, RelayCommandOrigin.voice);
        expect(res1.results.single.outcome, VoiceExecutionOutcome.accepted);
        expect(
          res1.results.single.outcome,
          isNot(VoiceExecutionOutcome.hardwareConfirmed),
        );

        // 2) Manual toggle logs with command_source = 'manual'
        await provider.sendGangRelayCommand(
          deviceId: 'SV-SW3-LIVE1',
          gangId: 'gang_2',
          state: true,
        );

        // 3) Socket rejected
        final sktRes = await provider.executeVoiceCommand(
          deviceId: 'SV-SKT2-TAMPER',
          recognizedText: 'Turn on kitchen',
        );
        expect(sktRes.hasError, isTrue);
        expect(sentCommands.length, 2);

        // 4) Disabled Switch rejected
        final disRes = await provider.executeVoiceCommand(
          deviceId: 'SV-SW3-DISABLED',
          recognizedText: 'Turn on kitchen',
        );
        expect(disRes.hasError, isTrue);

        // 5) Unauthorized / nonexistent device rejected
        final unauthRes = await provider.executeVoiceCommand(
          deviceId: 'SV-UNKNOWN-999',
          recognizedText: 'Turn on kitchen',
        );
        expect(unauthRes.hasError, isTrue);

        // 6) Partial failure on all-gang command reported honestly
        failGang2 = true;
        final partialRes = await provider.executeVoiceCommand(
          deviceId: 'SV-SW3-LIVE1',
          recognizedText: 'Turn off all lights',
        );
        expect(partialRes.isPartialFailure, isTrue);
        expect(partialRes.allSucceeded, isFalse);
        expect(partialRes.results.where((r) => r.isSuccess).length, 2);
        expect(partialRes.results.where((r) => !r.isSuccess).length, 1);
        failGang2 = false;

        // 7) Offline voice command uses existing sync_queue
        connResults = <ConnectivityResult>[ConnectivityResult.none];
        connCtrl.add(connResults);
        await Future<void>.delayed(const Duration(milliseconds: 20));

        final offlineRes = await provider.executeVoiceCommand(
          deviceId: 'SV-SW3-LIVE1',
          recognizedText: 'Turn off sala lights',
        );
        expect(offlineRes.allSucceeded, isTrue);
        expect(
          offlineRes.results.single.outcome,
          VoiceExecutionOutcome.queuedOffline,
        );
        expect(offlineRes.results.single.gangId, 'gang_3');
        final queueCounts = await dao.getQueueCounts();
        expect(queueCounts.pending, 1);

        // 8) Verify SQLite v5 VOICE_COMMAND_LOGS and CONTROL_LOGS (with token redaction)
        await provider.executeVoiceCommand(
          deviceId: 'SV-SW3-LIVE1',
          recognizedText:
              'scalevision://claim?v=1&id=SV-SW3-LIVE1&t=SECRET_TOKEN_XYZ',
        );
        final vLogs = await dao.getVoiceCommandLogs('house_demo');
        expect(vLogs.length, greaterThanOrEqualTo(4));
        expect(
          vLogs.any(
            (l) =>
                l.processingStatus == 'matchedSingle' &&
                l.recognizedText == 'Turn on kitchen lights',
          ),
          isTrue,
        );
        for (final l in vLogs) {
          expect(l.recognizedText, isNot(contains('SECRET_TOKEN_XYZ')));
        }

        final cLogs = await dao.getControlLogs(deviceId: 'SV-SW3-LIVE1');
        expect(
          cLogs.any(
            (l) =>
                l.outletGangId == 'gang_1' &&
                l.command == 'ON' &&
                l.commandSource == 'voice' &&
                l.executionStatus == 'accepted',
          ),
          isTrue,
        );
        expect(
          cLogs.any(
            (l) => l.outletGangId == 'gang_2' && l.commandSource == 'manual',
          ),
          isTrue,
        );
        expect(
          cLogs.any(
            (l) =>
                l.outletGangId == 'gang_3' &&
                l.commandSource == 'voice' &&
                l.executionStatus == 'queued_offline',
          ),
          isTrue,
        );

        provider.dispose();
        syncManager.dispose();
        conn.dispose();
        await connCtrl.close();
        registry.dispose();
        roomSvc.dispose();
        relay.dispose();
        await localDb.close();
        if (tempDir.existsSync()) {
          await tempDir.delete(recursive: true);
        }
      },
    );
  });

  group('DeviceCard & VoiceCommandSheet UI', () {
    testWidgets(
      'shows mic only on voice-enabled Switch cards and executes push-to-talk without obscuring manual toggles',
      (WidgetTester tester) async {
        final auth = AuthService(firebaseEnabled: false);
        final registry = DeviceRegistryService(firebaseEnabled: false);
        final relay = RelayControlService(firebaseEnabled: false);
        final rooms = RoomService(firebaseEnabled: false);

        final switchOn = buildThreeGangSwitch(
          deviceId: 'SV-SW3-UI-ON',
          status: DeviceClaimStatus.unclaimed,
          ownerHouseId: null,
        ).copyWith(serialNumber: 'SN-UI-ON');
        final socketDev = buildTwoGangSocket(
          deviceId: 'SV-SKT2-UI-NO',
          status: DeviceClaimStatus.unclaimed,
        );
        registry.registerDemoProvisionedDevice(
          device: switchOn,
          claimTokenHash: ClaimTokenHasher.hashToken('ui1'),
          normalizedSerial: 'SN-UI-ON',
        );
        registry.registerDemoProvisionedDevice(
          device: socketDev,
          claimTokenHash: ClaimTokenHasher.hashToken('ui2'),
          normalizedSerial: 'SV-SKT-001',
        );

        final provider = DeviceProvider(
          authService: auth,
          registryService: registry,
          relayService: relay,
          roomService: rooms,
        );
        provider.attach();
        await tester.pump(const Duration(milliseconds: 20));

        await provider.registerDevice(
          device: switchOn,
          customName: 'Bedroom Lights',
          voiceCommandsEnabled: true,
          gangs: const <String, GangConfig>{
            'gang_1': GangConfig(gangId: 'gang_1', customName: 'Kitchen'),
            'gang_2': GangConfig(gangId: 'gang_2', customName: 'Outside'),
            'gang_3': GangConfig(gangId: 'gang_3', customName: 'Living Room'),
          },
        );
        await provider.registerDevice(
          device: socketDev,
          customName: 'Kitchen Socket',
          voiceCommandsEnabled: true, // Ignored for Socket
          gangs: const <String, GangConfig>{
            'gang_1': GangConfig(gangId: 'gang_1', customName: 'Outlet 1'),
            'gang_2': GangConfig(gangId: 'gang_2', customName: 'Outlet 2'),
          },
        );
        await tester.pump(const Duration(milliseconds: 20));

        final speech = VoiceSpeechService(
          initializeOverride: ({onStatus, onError}) async => true,
          listenOverride:
              ({
                required onResult,
                required listenFor,
                required pauseFor,
                required localeId,
              }) async {
                onResult('Turn off kitchen lights', true);
              },
        );

        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider<DeviceProvider>.value(value: provider),
              Provider<VoiceSpeechService>.value(value: speech),
            ],
            child: const MaterialApp(home: DevicesScreen()),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('voice_mic_SV-SW3-UI-ON')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('voice_mic_SV-SKT2-UI-NO')),
          findsNothing,
        );
        // Manual switches are still visible.
        expect(
          find.byKey(const ValueKey('gang_switch_SV-SW3-UI-ON_gang_1')),
          findsOneWidget,
        );

        // Tap mic -> open push-to-talk sheet -> speak -> execute.
        await tester.tap(find.byKey(const ValueKey('voice_mic_SV-SW3-UI-ON')));
        await tester.pumpAndSettle();

        expect(find.text('Voice Control'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('voice_ptt_button')));
        await tester.pumpAndSettle();

        expect(find.text('"Turn off kitchen lights"'), findsOneWidget);
        expect(find.text('Kitchen — OFF'), findsOneWidget);
        expect(
          find.text('Command submitted to Gang 1 (Kitchen).'),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('voice_retry_button')),
          findsOneWidget,
        );

        speech.dispose();
        provider.dispose();
        registry.dispose();
        relay.dispose();
        rooms.dispose();
      },
    );
  });
}
