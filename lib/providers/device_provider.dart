import 'dart:async';

import 'package:flutter/foundation.dart';

import '../data/offline_device_repository.dart';
import '../models/gang_model.dart';
import '../models/household_device_model.dart';
import '../models/pending_registration_model.dart';
import '../models/physical_device_model.dart';
import '../models/qr_payload_model.dart';
import '../models/relay_command_model.dart';
import '../models/room_model.dart';
import '../models/sync_queue_item.dart';
import '../models/voice_command_models.dart';
import '../services/auth_service.dart';
import '../services/claim_token_hasher.dart';
import '../services/device_capability_resolver.dart';
import '../services/device_registry_service.dart';
import '../services/relay_control_service.dart';
import '../services/relay_routing_adapter.dart';
import '../services/room_service.dart';
import '../services/voice_command_interpreter.dart';

class _LocalGangExecutionState {
  _LocalGangExecutionState();

  bool? requestedState;
  bool isInFlight = false;
  bool isQueuedOffline = false;
  String? lastError;
  int? lastUpdatedAt;
  RelayCommand? lastCommand;
}

class DeviceLookupResult {
  const DeviceLookupResult({
    required this.payload,
    required this.physicalDevice,
    this.claimTokenHash,
  });

  final QrPayload payload;
  final PhysicalDevice physicalDevice;
  final String? claimTokenHash;
}

/// Manages registered household devices, rooms, live per-device runtime streams,
/// QR device registration, and capability-aware relay control.
class DeviceProvider extends ChangeNotifier {
  DeviceProvider({
    required AuthService authService,
    required DeviceRegistryService registryService,
    required RelayControlService relayService,
    required RoomService roomService,
    OfflineDeviceRepository? repository,
  }) : _authService = authService,
       _registryService = registryService,
       _relayService = relayService,
       _roomService = roomService,
       _repository = repository;

  final AuthService _authService;
  final DeviceRegistryService _registryService;
  final RelayControlService _relayService;
  final RoomService _roomService;
  final OfflineDeviceRepository? _repository;

  StreamSubscription<Map<String, HouseholdDevice>>? _householdDevicesSub;
  StreamSubscription<List<RoomModel>>? _roomsSub;
  StreamSubscription<SyncStatusSnapshot>? _syncStatusSub;
  final Map<String, StreamSubscription<PhysicalDevice?>> _physicalSubs =
      <String, StreamSubscription<PhysicalDevice?>>{};
  final Map<String, StreamSubscription<DeviceRuntime>> _runtimeSubs =
      <String, StreamSubscription<DeviceRuntime>>{};
  final Map<String, StreamSubscription<bool>> _legacyCmdSubs =
      <String, StreamSubscription<bool>>{};
  final Map<String, String> _legacyWatchedPaths = <String, String>{};
  final Map<String, bool> _legacyCmdByGangKey = <String, bool>{};
  final Map<String, _LocalGangExecutionState> _gangStates =
      <String, _LocalGangExecutionState>{};

  Map<String, HouseholdDevice> _assignments = <String, HouseholdDevice>{};
  final Map<String, PhysicalDevice> _physicalById = <String, PhysicalDevice>{};
  final Map<String, DeviceRuntime> _runtimeById = <String, DeviceRuntime>{};
  List<RoomModel> _rooms = <RoomModel>[];
  bool _isAttached = false;

  String get houseId => _authService.houseId;
  bool get isAttached => _isAttached;
  RelayControlService get relayService => _relayService;
  List<RoomModel> get rooms => List<RoomModel>.unmodifiable(_rooms);

  static String _gangKey(String deviceId, String gangId) =>
      '$deviceId::$gangId';

  Set<String> get boundLegacyRelayPaths {
    final bound = <String>{};
    for (final assignment in _assignments.values) {
      for (final gang in assignment.gangs.values) {
        final normalized = RelayRoutingAdapter.normalizeLegacyPath(
          gang.legacyRelayPath,
        );
        if (normalized != null &&
            RelayRoutingAdapter.allowedLegacyPaths.contains(normalized)) {
          bound.add(normalized);
        }
      }
    }
    return Set<String>.unmodifiable(bound);
  }

  List<RegisteredDeviceView> get unassignedDevices {
    final validRoomIds = _rooms.map((r) => r.roomId).toSet();
    return devices
        .where((d) => d.roomId == null || !validRoomIds.contains(d.roomId))
        .toList();
  }

  List<RegisteredDeviceView> get devices {
    final list =
        _assignments.values
            .map(
              (assignment) => RegisteredDeviceView(
                assignment: assignment,
                physical: _physicalById[assignment.deviceId],
                runtime: _runtimeById[assignment.deviceId],
              ),
            )
            .toList()
          ..sort((a, b) => a.displayName.compareTo(b.displayName));
    return list;
  }

  RegisteredDeviceView? deviceById(String deviceId) {
    final assignment = _assignments[deviceId];
    if (assignment == null) return null;
    return RegisteredDeviceView(
      assignment: assignment,
      physical: _physicalById[deviceId],
      runtime: _runtimeById[deviceId],
    );
  }

  List<RegisteredDeviceView> devicesInRoom(String? roomId) {
    return devices.where((d) => d.roomId == roomId).toList();
  }

  /// Attaches realtime listeners (and SQLite cache hydration when available)
  /// for the active household's devices and rooms.
  void attach() {
    final id = houseId;
    if (id.isEmpty) return;
    detach();
    _isAttached = true;

    final repo = _repository;
    if (repo != null) {
      unawaited(_hydrateFromCache(repo, id));
      _syncStatusSub = repo.syncStatusStream.listen((status) {
        if (status.state != AppSyncState.syncing) {
          unawaited(_refreshPendingRelayCommands());
        }
      }, onError: (_, _) {});
    }

    final roomsStream = repo != null
        ? repo.watchRooms(id)
        : _roomService.watchRooms(id);
    _roomsSub = roomsStream.listen((rooms) {
      _rooms = rooms;
      notifyListeners();
    }, onError: (_, _) {});

    final devicesStream = repo != null
        ? repo.watchHouseholdDevices(id)
        : _registryService.watchHouseholdDevices(id);
    _householdDevicesSub = devicesStream.listen((assignments) {
      _assignments = assignments;
      _syncPerDeviceSubscriptions(assignments.keys.toSet());
      _syncLegacyRelaySubscriptions(assignments);
      notifyListeners();
    }, onError: (_, _) {});
  }

  Future<void> _hydrateFromCache(
    OfflineDeviceRepository repo,
    String expectedHouseId,
  ) async {
    final cachedRooms = await repo.loadCachedRooms(expectedHouseId);
    final cachedDevices = await repo.loadCachedDevices(expectedHouseId);
    if (!_isAttached || houseId != expectedHouseId) return;

    var changed = false;
    if (_rooms.isEmpty && cachedRooms.isNotEmpty) {
      _rooms = cachedRooms;
      changed = true;
    }
    if (cachedDevices.isNotEmpty) {
      if (_assignments.isEmpty) {
        _assignments = <String, HouseholdDevice>{
          for (final view in cachedDevices) view.deviceId: view.assignment,
        };
        _syncPerDeviceSubscriptions(_assignments.keys.toSet());
        _syncLegacyRelaySubscriptions(_assignments);
        changed = true;
      }
      for (final view in cachedDevices) {
        if (view.physical != null &&
            !_physicalById.containsKey(view.deviceId)) {
          _physicalById[view.deviceId] = view.physical!;
          changed = true;
        }
        if (view.runtime != null && !_runtimeById.containsKey(view.deviceId)) {
          _runtimeById[view.deviceId] = view.runtime!;
          changed = true;
        }
      }
    }
    if (changed) {
      notifyListeners();
    }
    await _refreshPendingRelayCommands();
  }

  Future<void> _refreshPendingRelayCommands() async {
    final repo = _repository;
    if (repo == null || !_isAttached) return;
    final currentHouseId = houseId;
    final pendingItems = await repo.loadPendingRelayCommands(currentHouseId);
    if (!_isAttached || houseId != currentHouseId) return;

    final activeKeys = <String>{};
    var changed = false;

    for (final item in pendingItems) {
      final cmd = RelayCommand.fromMap(item.payload);
      final key = _gangKey(cmd.deviceId, cmd.gangId);
      activeKeys.add(key);
      final existing = _gangStates[key] ?? _LocalGangExecutionState();
      if (existing.isInFlight ||
          (existing.lastUpdatedAt != null &&
              existing.lastUpdatedAt! > item.updatedAt)) {
        continue;
      }
      final isFailed = item.status == SyncOperationStatus.failed;
      existing.requestedState = cmd.desiredState;
      existing.isInFlight = false;
      existing.isQueuedOffline = !isFailed;
      existing.lastError = isFailed
          ? (item.lastError ?? 'Queued relay sync failed')
          : null;
      existing.lastUpdatedAt = item.updatedAt;
      existing.lastCommand = cmd;
      _gangStates[key] = existing;
      changed = true;
    }

    for (final entry in _gangStates.entries) {
      if (!entry.value.isInFlight &&
          entry.value.isQueuedOffline &&
          !activeKeys.contains(entry.key)) {
        entry.value.isQueuedOffline = false;
        entry.value.lastError = null;
        changed = true;
      }
    }

    if (changed) {
      notifyListeners();
    }
  }

  void _syncLegacyRelaySubscriptions(Map<String, HouseholdDevice> assignments) {
    final desired = <String, String>{};
    for (final assignment in assignments.values) {
      for (final gang in assignment.gangs.values) {
        final path = RelayRoutingAdapter.normalizeLegacyPath(
          gang.legacyRelayPath,
        );
        if (path != null &&
            RelayRoutingAdapter.allowedLegacyPaths.contains(path)) {
          desired[_gangKey(assignment.deviceId, gang.gangId)] = path;
        }
      }
    }

    final removedKeys = _legacyCmdSubs.keys
        .where(
          (k) =>
              !desired.containsKey(k) || _legacyWatchedPaths[k] != desired[k],
        )
        .toList();
    for (final key in removedKeys) {
      _legacyCmdSubs.remove(key)?.cancel();
      _legacyWatchedPaths.remove(key);
      _legacyCmdByGangKey.remove(key);
    }

    for (final entry in desired.entries) {
      if (_legacyCmdSubs.containsKey(entry.key)) continue;
      final parts = entry.key.split('::');
      if (parts.length != 2) continue;
      final deviceId = parts[0];
      final gangId = parts[1];
      _legacyWatchedPaths[entry.key] = entry.value;
      _legacyCmdSubs[entry.key] = _relayService
          .watchGangRelayCommand(
            deviceId: deviceId,
            gangId: gangId,
            legacyRelayPath: entry.value,
          )
          .listen((val) {
            _legacyCmdByGangKey[entry.key] = val;
            notifyListeners();
          }, onError: (_, _) {});
    }
  }

  void _syncPerDeviceSubscriptions(Set<String> activeIds) {
    final repo = _repository;
    final removedIds = _physicalSubs.keys
        .where((id) => !activeIds.contains(id))
        .toList();
    for (final id in removedIds) {
      _physicalSubs.remove(id)?.cancel();
      _runtimeSubs.remove(id)?.cancel();
      _physicalById.remove(id);
      _runtimeById.remove(id);
      _gangStates.removeWhere((k, _) => k.startsWith('$id::'));
    }

    for (final id in activeIds) {
      if (!_physicalSubs.containsKey(id)) {
        final stream = repo != null
            ? repo.watchPhysicalDevice(id)
            : _registryService.watchPhysicalDevice(id);
        _physicalSubs[id] = stream.listen((physical) {
          if (physical != null) {
            _physicalById[id] = physical;
          } else {
            _physicalById.remove(id);
          }
          notifyListeners();
        }, onError: (_, _) {});
      }
      if (!_runtimeSubs.containsKey(id)) {
        final stream = repo != null
            ? repo.watchDeviceRuntime(id)
            : _registryService.watchDeviceRuntime(id);
        _runtimeSubs[id] = stream.listen((runtime) {
          _runtimeById[id] = runtime;
          final runtimeGangs = runtime.gangs;
          for (final entry in runtimeGangs.entries) {
            final key = _gangKey(id, entry.key);
            final local = _gangStates[key];
            if (local != null &&
                !local.isInFlight &&
                !local.isQueuedOffline &&
                entry.value.relayState != null &&
                entry.value.relayState == entry.value.relayCmd) {
              local.lastError = null;
            }
          }
          notifyListeners();
        }, onError: (_, _) {});
      }
    }
  }

  /// Parses [rawQr], retrieves trusted metadata from `/device_registry`, and
  /// verifies claim eligibility for the active household.
  ///
  /// When offline (and not in demo mode), stores a non-authoritative pending
  /// intent in SQLite and throws [DeviceRegistrationErrorCode.offlinePending].
  Future<DeviceLookupResult> lookupDeviceForQr(String rawQr) async {
    final payload = QrPayload.parse(rawQr);
    final claimTokenHash = ClaimTokenHasher.hashToken(payload.claimToken);
    final repo = _repository;

    if (repo != null && repo.firebaseEnabled && !repo.isNetworkOnline) {
      await repo.savePendingRegistration(houseId: houseId, payload: payload);
      throw const DeviceRegistrationException(
        DeviceRegistrationErrorCode.offlinePending,
        'Pending Verification — Internet connection required to register this device.',
      );
    }

    final physical = repo != null
        ? await repo.fetchPhysicalDevice(payload.deviceId)
        : await _registryService.fetchPhysicalDevice(payload.deviceId);
    _registryService.validateClaimEligibility(
      device: physical,
      houseId: houseId,
    );
    return DeviceLookupResult(
      payload: payload,
      physicalDevice: physical,
      claimTokenHash: claimTokenHash,
    );
  }

  Future<List<PendingRegistration>> loadPendingRegistrations() async {
    final repo = _repository;
    if (repo == null) return <PendingRegistration>[];
    return repo.getPendingRegistrations(houseId);
  }

  Future<PhysicalDevice> revalidatePendingRegistration(String deviceId) async {
    final repo = _repository;
    if (repo == null) {
      final physical = await _registryService.fetchPhysicalDevice(deviceId);
      _registryService.validateClaimEligibility(
        device: physical,
        houseId: houseId,
      );
      return physical;
    }
    return repo.revalidatePendingRegistration(
      houseId: houseId,
      deviceId: deviceId,
    );
  }

  Future<void> clearPendingRegistration(String deviceId) async {
    final repo = _repository;
    if (repo == null) return;
    await repo.clearPendingRegistration(houseId, deviceId);
  }

  /// Claims and registers [device] to the active household with user-chosen
  /// device name, room, per-gang labels, and Switch voice command setting.
  Future<void> registerDevice({
    required PhysicalDevice device,
    required String customName,
    String? roomId,
    required Map<String, GangConfig> gangs,
    String? claimTokenHash,
    bool voiceCommandsEnabled = false,
  }) async {
    final effectiveVoice = DeviceCapabilityResolver.supportsVoiceCommands(
      device.deviceType,
      enabled: voiceCommandsEnabled,
    );
    final assignment = HouseholdDevice(
      deviceId: device.deviceId,
      customName: customName.trim().isNotEmpty
          ? customName.trim()
          : (device.inventoryLabel?.trim().isNotEmpty == true
                ? device.inventoryLabel!.trim()
                : device.hardwareModel),
      roomId: roomId,
      registeredAt: DateTime.now().millisecondsSinceEpoch,
      voiceCommandsEnabled: effectiveVoice,
      gangs: gangs,
    );

    final repo = _repository;
    if (repo != null) {
      await repo.claimAndRegisterDevice(
        houseId: houseId,
        device: device,
        assignment: assignment,
        claimTokenHash: claimTokenHash,
      );
      _assignments = Map<String, HouseholdDevice>.from(_assignments)
        ..[device.deviceId] = assignment;
      notifyListeners();
      return;
    }

    await _registryService.claimAndRegisterDevice(
      houseId: houseId,
      device: device,
      assignment: assignment,
      claimTokenHash: claimTokenHash,
    );
  }

  /// Computes the live control & feedback snapshot for a specific physical gang,
  /// distinguishing confirmed hardware state from requested/pending/error states.
  GangControlSnapshot gangControlSnapshot(String deviceId, String gangId) {
    final key = _gangKey(deviceId, gangId);
    final runtime = _runtimeById[deviceId]?.gangs[gangId];
    final local = _gangStates[key];
    final assignment = _assignments[deviceId];
    final legacyPath = assignment?.gangs[gangId]?.legacyRelayPath;
    final isLegacyRoute = RelayRoutingAdapter.isAllowedLegacyPath(legacyPath);
    final legacyCmd = _legacyCmdByGangKey[key];

    final confirmedState = runtime?.relayState;
    final hasHardwareFeedback = confirmedState != null;
    final bool? requestedState =
        local?.requestedState ??
        (isLegacyRoute ? legacyCmd : null) ??
        runtime?.relayCmd;

    final RelayDisplayState displayState;
    if (local?.isInFlight == true) {
      displayState = RelayDisplayState.pending;
    } else if (local?.isQueuedOffline == true) {
      displayState = local?.lastError != null
          ? RelayDisplayState.error
          : RelayDisplayState.pending;
    } else if (local?.lastError != null) {
      displayState = RelayDisplayState.error;
    } else if (hasHardwareFeedback &&
        runtime != null &&
        runtime.isPendingConfirmation) {
      displayState = RelayDisplayState.pending;
    } else if (hasHardwareFeedback) {
      displayState = confirmedState == true
          ? RelayDisplayState.on
          : RelayDisplayState.off;
    } else if (requestedState != null) {
      displayState = requestedState == true
          ? RelayDisplayState.on
          : RelayDisplayState.off;
    } else {
      displayState = RelayDisplayState.unknown;
    }

    return GangControlSnapshot(
      deviceId: deviceId,
      gangId: gangId,
      requestedState: requestedState,
      confirmedState: confirmedState,
      displayState: displayState,
      isInFlight: local?.isInFlight ?? false,
      isQueuedOffline: local?.isQueuedOffline ?? false,
      isLegacyRoute: isLegacyRoute,
      hasHardwareFeedback: hasHardwareFeedback,
      lastError: local?.lastError,
      lastUpdatedAt: local?.lastUpdatedAt,
    );
  }

  /// Sends a validated relay command for a specific registered physical gang,
  /// preserving legacy route compatibility, offline queueing, and control logs.
  Future<GangControlSnapshot> sendGangRelayCommand({
    required String deviceId,
    required String gangId,
    required bool state,
    String? legacyRelayPath,
    RelayCommandOrigin origin = RelayCommandOrigin.app,
    int? voiceCommandId,
  }) async {
    final key = _gangKey(deviceId, gangId);
    final current = _gangStates[key];
    if (current?.isInFlight == true) {
      throw const RelayRoutingException(
        RelayRoutingErrorCode.commandInFlight,
        'A relay command is already in progress for this gang.',
      );
    }

    final command = RelayRoutingAdapter.resolveAndValidateCommand(
      householdId: houseId,
      view: deviceById(deviceId),
      gangId: gangId,
      desiredState: state,
      legacyPathOverride: legacyRelayPath,
      origin: origin,
    );

    final controlSource = origin == RelayCommandOrigin.voice
        ? 'voice'
        : 'manual';
    final now = DateTime.now().millisecondsSinceEpoch;
    final stateEntry = _gangStates.putIfAbsent(
      key,
      () => _LocalGangExecutionState(),
    );
    stateEntry
      ..requestedState = state
      ..isInFlight = true
      ..isQueuedOffline = false
      ..lastError = null
      ..lastUpdatedAt = now
      ..lastCommand = command;
    notifyListeners();

    try {
      final repo = _repository;
      var queuedOffline = false;
      if (repo != null) {
        queuedOffline = await repo.sendRelayCommand(command: command);
      } else {
        await _relayService.executeCommand(command);
      }

      stateEntry
        ..isInFlight = false
        ..isQueuedOffline = queuedOffline
        ..lastError = null
        ..lastUpdatedAt = DateTime.now().millisecondsSinceEpoch;
      if (!command.isLegacyRoute && _runtimeById[deviceId] == null) {
        _runtimeById[deviceId] = DeviceRuntime(
          deviceId: deviceId,
          online: true,
          lastSeen: DateTime.now().millisecondsSinceEpoch,
          gangs: <String, GangRuntime>{
            gangId: GangRuntime(gangId: gangId, relayCmd: state),
          },
        );
      } else if (!command.isLegacyRoute && _runtimeById[deviceId] != null) {
        final rt = _runtimeById[deviceId]!;
        final updatedGangs = Map<String, GangRuntime>.from(rt.gangs);
        final prevGang = updatedGangs[gangId];
        updatedGangs[gangId] = GangRuntime(
          gangId: gangId,
          relayCmd: state,
          relayState: prevGang?.relayState,
          telemetry: prevGang?.telemetry,
        );
        _runtimeById[deviceId] = DeviceRuntime(
          deviceId: rt.deviceId,
          online: rt.online,
          lastSeen: rt.lastSeen,
          firmwareVersion: rt.firmwareVersion,
          gangs: updatedGangs,
        );
      }
      notifyListeners();
      final snapshot = gangControlSnapshot(deviceId, gangId);
      final execStatus = queuedOffline
          ? 'queued_offline'
          : (snapshot.hasHardwareFeedback && snapshot.confirmedState == state
                ? 'hardware_confirmed'
                : 'accepted');
      await _recordControlLog(
        ControlLogEntry(
          deviceId: deviceId,
          outletGangId: gangId,
          userId: houseId,
          voiceCommandId: voiceCommandId,
          command: command.commandLabel,
          commandSource: controlSource,
          executionStatus: execStatus,
          executedAt: DateTime.now().millisecondsSinceEpoch,
        ),
      );
      return snapshot;
    } on RelayRoutingException catch (e) {
      stateEntry
        ..isInFlight = false
        ..isQueuedOffline = false
        ..lastError = e.message
        ..requestedState =
            _runtimeById[deviceId]?.gangs[gangId]?.relayState ??
            _legacyCmdByGangKey[key]
        ..lastUpdatedAt = DateTime.now().millisecondsSinceEpoch;
      notifyListeners();
      await _recordControlLog(
        ControlLogEntry(
          deviceId: deviceId,
          outletGangId: gangId,
          userId: houseId,
          voiceCommandId: voiceCommandId,
          command: command.commandLabel,
          commandSource: controlSource,
          executionStatus: 'failed',
          executedAt: DateTime.now().millisecondsSinceEpoch,
        ),
      );
      rethrow;
    } catch (e) {
      stateEntry
        ..isInFlight = false
        ..isQueuedOffline = false
        ..lastError = 'Failed to send relay command: $e'
        ..requestedState =
            _runtimeById[deviceId]?.gangs[gangId]?.relayState ??
            _legacyCmdByGangKey[key]
        ..lastUpdatedAt = DateTime.now().millisecondsSinceEpoch;
      notifyListeners();
      await _recordControlLog(
        ControlLogEntry(
          deviceId: deviceId,
          outletGangId: gangId,
          userId: houseId,
          voiceCommandId: voiceCommandId,
          command: command.commandLabel,
          commandSource: controlSource,
          executionStatus: 'failed',
          executedAt: DateTime.now().millisecondsSinceEpoch,
        ),
      );
      throw RelayRoutingException(
        RelayRoutingErrorCode.networkError,
        stateEntry.lastError!,
      );
    }
  }

  /// Interprets spoken text locally using [device]'s live gang labels, logs
  /// the voice command in `voice_command_logs`, and executes validated relay
  /// commands through [sendGangRelayCommand].
  Future<VoiceCommandExecutionSummary> executeVoiceCommand({
    required String deviceId,
    required String recognizedText,
  }) async {
    final cleanUid = houseId.trim();
    final now = DateTime.now().millisecondsSinceEpoch;
    final view = deviceById(deviceId);
    final sanitizedText = VoiceCommandLogEntry.redactSensitive(recognizedText);

    Future<VoiceCommandExecutionSummary> rejectWithMessage(
      String msg, {
      VoiceCommandInterpretation? interp,
      String status = 'rejected',
    }) async {
      int? logId;
      if (cleanUid.isNotEmpty) {
        logId = await _recordVoiceCommandLog(
          VoiceCommandLogEntry(
            userId: cleanUid,
            deviceId: deviceId,
            recognizedText: sanitizedText,
            interpretedAction: interp?.summaryLabel,
            processingStatus: status,
            createdAt: now,
          ),
        );
      }
      return VoiceCommandExecutionSummary(
        recognizedText: sanitizedText,
        interpretation:
            interp ??
            VoiceCommandInterpretation(
              rawText: sanitizedText,
              normalizedText: VoiceCommandInterpreter.normalizeText(
                sanitizedText,
              ),
              status: VoiceCommandParseStatus.unknownTarget,
              errorMessage: msg,
            ),
        results: const <VoiceGangExecutionResult>[],
        statusMessage: msg,
        voiceCommandLogId: logId,
        hasError: true,
      );
    }

    if (cleanUid.isEmpty) {
      return rejectWithMessage(
        'You must be signed in to execute voice commands.',
        status: 'unauthorized',
      );
    }
    if (view == null) {
      return rejectWithMessage(
        'This device is not registered to your household.',
        status: 'device_not_registered',
      );
    }
    final physical = view.physical;
    if (physical == null ||
        physical.claimStatus != DeviceClaimStatus.claimed ||
        physical.ownerHouseId?.trim() != cleanUid) {
      return rejectWithMessage(
        'This device is unavailable or does not belong to your household.',
        status: 'unauthorized_device',
      );
    }
    if (physical.deviceType != ScaleDeviceType.switchDevice) {
      return rejectWithMessage(
        'Monitoring sockets do not support voice relay control.',
        status: 'socket_rejected',
      );
    }
    if (!view.isVoiceControlEnabled) {
      return rejectWithMessage(
        'Voice commands are disabled for ${view.displayName}.',
        status: 'voice_disabled',
      );
    }

    final interpretation = VoiceCommandInterpreter.interpret(
      rawText: sanitizedText,
      device: view,
    );

    if (!interpretation.isExecutable || interpretation.action == null) {
      return rejectWithMessage(
        interpretation.errorMessage ?? 'Could not understand command.',
        interp: interpretation,
        status: interpretation.status.name,
      );
    }

    final desiredState = interpretation.action!.desiredState;
    final logId = await _recordVoiceCommandLog(
      VoiceCommandLogEntry(
        userId: cleanUid,
        deviceId: deviceId,
        recognizedText: sanitizedText,
        interpretedAction: interpretation.summaryLabel,
        processingStatus: interpretation.status.name,
        createdAt: now,
      ),
    );

    final results = <VoiceGangExecutionResult>[];
    for (final target in interpretation.targets) {
      try {
        final snapshot = await sendGangRelayCommand(
          deviceId: deviceId,
          gangId: target.gangId,
          state: desiredState,
          origin: RelayCommandOrigin.voice,
          voiceCommandId: logId,
        );
        final VoiceExecutionOutcome outcome;
        final String msg;
        if (snapshot.isQueuedOffline) {
          outcome = VoiceExecutionOutcome.queuedOffline;
          msg =
              'Offline: ${target.label} ${interpretation.action!.label} queued for sync.';
        } else if (snapshot.hasHardwareFeedback &&
            snapshot.confirmedState == desiredState) {
          outcome = VoiceExecutionOutcome.hardwareConfirmed;
          msg =
              'Hardware confirmed ${target.label} (Gang ${target.gangNumber}) ${interpretation.action!.label}.';
        } else {
          outcome = VoiceExecutionOutcome.accepted;
          msg =
              'Command submitted to Gang ${target.gangNumber} (${target.label}).';
        }
        results.add(
          VoiceGangExecutionResult(
            deviceId: deviceId,
            gangId: target.gangId,
            gangNumber: target.gangNumber,
            gangLabel: target.label,
            desiredState: desiredState,
            outcome: outcome,
            message: msg,
          ),
        );
      } on RelayRoutingException catch (e) {
        results.add(
          VoiceGangExecutionResult(
            deviceId: deviceId,
            gangId: target.gangId,
            gangNumber: target.gangNumber,
            gangLabel: target.label,
            desiredState: desiredState,
            outcome: VoiceExecutionOutcome.failed,
            message: 'Failed on ${target.label}: ${e.message}',
          ),
        );
      }
    }

    final successCount = results.where((r) => r.isSuccess).length;
    final failureCount = results.length - successCount;
    final partialFailure = successCount > 0 && failureCount > 0;
    final allFailed = successCount == 0 && results.isNotEmpty;

    final String summaryMsg;
    if (allFailed) {
      summaryMsg = results.first.message;
    } else if (partialFailure) {
      summaryMsg =
          '$successCount of ${results.length} gangs succeeded; $failureCount failed.';
    } else if (results.length == 1) {
      summaryMsg = results.first.message;
    } else if (results.any(
      (r) => r.outcome == VoiceExecutionOutcome.queuedOffline,
    )) {
      summaryMsg =
          'Queued ${results.length} switch gangs ${interpretation.action!.label} for offline sync.';
    } else {
      summaryMsg =
          'Submitted ${interpretation.action!.label} command to ${results.length} switch gangs.';
    }

    return VoiceCommandExecutionSummary(
      recognizedText: sanitizedText,
      interpretation: interpretation,
      results: results,
      statusMessage: summaryMsg,
      voiceCommandLogId: logId,
      hasError: allFailed,
      isPartialFailure: partialFailure,
    );
  }

  Future<int?> _recordVoiceCommandLog(VoiceCommandLogEntry entry) async {
    final repo = _repository;
    if (repo == null) return null;
    return repo.recordVoiceCommandLog(houseId, entry);
  }

  Future<void> _recordControlLog(ControlLogEntry entry) async {
    final repo = _repository;
    if (repo == null) return;
    await repo.recordControlLog(houseId, entry);
  }

  /// Retries the most recent failed command for `(deviceId, gangId)`.
  Future<GangControlSnapshot?> retryGangCommand(
    String deviceId,
    String gangId,
  ) async {
    final key = _gangKey(deviceId, gangId);
    final last = _gangStates[key]?.lastCommand;
    if (last == null) return null;
    return sendGangRelayCommand(
      deviceId: deviceId,
      gangId: gangId,
      state: last.desiredState,
      legacyRelayPath: last.isLegacyRoute ? last.resolvedPath : null,
    );
  }

  /// Sends a relay command for a specific gang, automatically routing through
  /// [RelayRoutingAdapter] to validated legacy paths or canonical
  /// `/device_runtime/{deviceId}/gangs/{gangId}/relayCmd`.
  Future<void> toggleGangRelay({
    required String deviceId,
    required String gangId,
    required bool state,
    String? legacyRelayPath,
  }) async {
    await sendGangRelayCommand(
      deviceId: deviceId,
      gangId: gangId,
      state: state,
      legacyRelayPath: legacyRelayPath,
    );
  }

  Future<void> updateDevice(HouseholdDevice assignment) async {
    final repo = _repository;
    if (repo != null) {
      await repo.updateHouseholdDevice(
        houseId: houseId,
        assignment: assignment,
      );
      _assignments = Map<String, HouseholdDevice>.from(_assignments)
        ..[assignment.deviceId] = assignment;
      notifyListeners();
      return;
    }
    await _registryService.updateHouseholdDevice(
      houseId: houseId,
      assignment: assignment,
    );
  }

  Future<void> unregisterDevice(String deviceId) async {
    final repo = _repository;
    if (repo != null) {
      await repo.unregisterDevice(houseId: houseId, deviceId: deviceId);
      return;
    }
    await _registryService.unregisterDevice(
      houseId: houseId,
      deviceId: deviceId,
    );
  }

  Future<RoomModel> createRoom(String name) async {
    final repo = _repository;
    if (repo != null) {
      final created = await repo.createRoom(houseId: houseId, name: name);
      _rooms = List<RoomModel>.from(_rooms)..add(created);
      _rooms.sort((a, b) => a.name.compareTo(b.name));
      notifyListeners();
      return created;
    }
    return _roomService.createRoom(houseId: houseId, name: name);
  }

  Future<void> renameRoom(String roomId, String newName) async {
    final repo = _repository;
    if (repo != null) {
      await repo.renameRoom(houseId: houseId, roomId: roomId, newName: newName);
      _rooms =
          _rooms
              .map(
                (r) => r.roomId == roomId
                    ? RoomModel(
                        roomId: r.roomId,
                        name: newName.trim(),
                        createdAt: r.createdAt,
                      )
                    : r,
              )
              .toList()
            ..sort((a, b) => a.name.compareTo(b.name));
      notifyListeners();
      return;
    }
    await _roomService.renameRoom(
      houseId: houseId,
      roomId: roomId,
      newName: newName,
    );
  }

  Future<void> deleteRoom(String roomId) async {
    final repo = _repository;
    if (repo != null) {
      await repo.deleteRoom(houseId: houseId, roomId: roomId);
      _rooms = _rooms.where((r) => r.roomId != roomId).toList();
      notifyListeners();
      return;
    }
    await _roomService.deleteRoom(houseId: houseId, roomId: roomId);
  }

  void detach() {
    _isAttached = false;
    _householdDevicesSub?.cancel();
    _householdDevicesSub = null;
    _roomsSub?.cancel();
    _roomsSub = null;
    _syncStatusSub?.cancel();
    _syncStatusSub = null;
    for (final sub in _physicalSubs.values) {
      sub.cancel();
    }
    for (final sub in _runtimeSubs.values) {
      sub.cancel();
    }
    for (final sub in _legacyCmdSubs.values) {
      sub.cancel();
    }
    _physicalSubs.clear();
    _runtimeSubs.clear();
    _legacyCmdSubs.clear();
    _legacyWatchedPaths.clear();
    _legacyCmdByGangKey.clear();
    _gangStates.clear();
    _assignments = <String, HouseholdDevice>{};
    _physicalById.clear();
    _runtimeById.clear();
    _rooms = <RoomModel>[];
  }

  @override
  void dispose() {
    detach();
    super.dispose();
  }
}
