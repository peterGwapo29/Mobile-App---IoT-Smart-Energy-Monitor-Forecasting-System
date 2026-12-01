import 'dart:async';

import 'package:flutter/foundation.dart';

import '../data/offline_device_repository.dart';
import '../models/gang_model.dart';
import '../models/household_device_model.dart';
import '../models/pending_registration_model.dart';
import '../models/physical_device_model.dart';
import '../models/qr_payload_model.dart';
import '../models/room_model.dart';
import '../services/auth_service.dart';
import '../services/claim_token_hasher.dart';
import '../services/device_registry_service.dart';
import '../services/relay_control_service.dart';
import '../services/room_service.dart';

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
  final Map<String, StreamSubscription<PhysicalDevice?>> _physicalSubs =
      <String, StreamSubscription<PhysicalDevice?>>{};
  final Map<String, StreamSubscription<DeviceRuntime>> _runtimeSubs =
      <String, StreamSubscription<DeviceRuntime>>{};

  Map<String, HouseholdDevice> _assignments = <String, HouseholdDevice>{};
  final Map<String, PhysicalDevice> _physicalById = <String, PhysicalDevice>{};
  final Map<String, DeviceRuntime> _runtimeById = <String, DeviceRuntime>{};
  List<RoomModel> _rooms = <RoomModel>[];
  bool _isAttached = false;

  String get houseId => _authService.houseId;
  bool get isAttached => _isAttached;
  List<RoomModel> get rooms => List<RoomModel>.unmodifiable(_rooms);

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
    }

    final roomsStream = repo != null
        ? repo.watchRooms(id)
        : _roomService.watchRooms(id);
    _roomsSub = roomsStream.listen((rooms) {
      _rooms = rooms;
      notifyListeners();
    });

    final devicesStream = repo != null
        ? repo.watchHouseholdDevices(id)
        : _registryService.watchHouseholdDevices(id);
    _householdDevicesSub = devicesStream.listen((assignments) {
      _assignments = assignments;
      _syncPerDeviceSubscriptions(assignments.keys.toSet());
      notifyListeners();
    });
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
    if (_assignments.isEmpty && cachedDevices.isNotEmpty) {
      final map = <String, HouseholdDevice>{};
      for (final view in cachedDevices) {
        map[view.deviceId] = view.assignment;
        if (view.physical != null) {
          _physicalById.putIfAbsent(view.deviceId, () => view.physical!);
        }
        if (view.runtime != null) {
          _runtimeById.putIfAbsent(view.deviceId, () => view.runtime!);
        }
      }
      _assignments = map;
      changed = true;
    }
    if (changed) {
      notifyListeners();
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
        });
      }
      if (!_runtimeSubs.containsKey(id)) {
        final stream = repo != null
            ? repo.watchDeviceRuntime(id)
            : _registryService.watchDeviceRuntime(id);
        _runtimeSubs[id] = stream.listen((runtime) {
          _runtimeById[id] = runtime;
          notifyListeners();
        });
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
  /// device name, room, and per-gang labels.
  Future<void> registerDevice({
    required PhysicalDevice device,
    required String customName,
    String? roomId,
    required Map<String, GangConfig> gangs,
    String? claimTokenHash,
  }) async {
    final assignment = HouseholdDevice(
      deviceId: device.deviceId,
      customName: customName.trim().isNotEmpty
          ? customName.trim()
          : device.hardwareModel,
      roomId: roomId,
      registeredAt: DateTime.now().millisecondsSinceEpoch,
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

  /// Sends a relay command for a specific gang, automatically routing to
  /// `legacyRelayPath` if configured on the gang or falling back to
  /// `/device_runtime/{deviceId}/gangs/{gangId}/relayCmd`.
  Future<void> toggleGangRelay({
    required String deviceId,
    required String gangId,
    required bool state,
    String? legacyRelayPath,
  }) async {
    final effectiveLegacyPath =
        legacyRelayPath ??
        _assignments[deviceId]?.gangs[gangId]?.legacyRelayPath;
    await _relayService.setGangRelay(
      deviceId: deviceId,
      gangId: gangId,
      state: state,
      legacyRelayPath: effectiveLegacyPath,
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
    for (final sub in _physicalSubs.values) {
      sub.cancel();
    }
    for (final sub in _runtimeSubs.values) {
      sub.cancel();
    }
    _physicalSubs.clear();
    _runtimeSubs.clear();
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
