import 'dart:io';

import 'package:flutter/foundation.dart';

import '../models/device_capabilities_model.dart';
import '../models/gang_model.dart';
import '../models/physical_device_model.dart';
import '../models/provisioned_device_result.dart';
import '../services/admin_auth_service.dart';
import '../services/device_provisioning_service.dart';
import '../services/qr_label_exporter.dart';

/// State manager for the administrative Device Provisioning module.
class AdminProvisioningProvider extends ChangeNotifier {
  AdminProvisioningProvider({
    required AdminAuthService adminAuthService,
    required DeviceProvisioningService provisioningService,
    required QrLabelExporter labelExporter,
  }) : _adminAuth = adminAuthService,
       _provisioning = provisioningService,
       _exporter = labelExporter;

  final AdminAuthService _adminAuth;
  final DeviceProvisioningService _provisioning;
  final QrLabelExporter _exporter;

  bool _isAdmin = false;
  bool _isCheckingAdmin = false;
  bool _isLoading = false;
  String? _error;
  List<PhysicalDevice> _devices = <PhysicalDevice>[];
  String _searchQuery = '';
  ScaleDeviceType? _typeFilter;
  DeviceClaimStatus? _statusFilter;
  final Map<String, ProvisionedDeviceResult> _sessionQrByDeviceId =
      <String, ProvisionedDeviceResult>{};

  bool get isAdmin => _isAdmin;
  bool get isCheckingAdmin => _isCheckingAdmin;
  bool get isFirebaseEnabled => _adminAuth.firebaseEnabled;
  bool get isDebugMockAllowed => _adminAuth.isDebugMockAllowed;
  bool get isDebugMockSession => _adminAuth.isDebugMockSession;
  bool get isPersistingToFirebase => _provisioning.isUsingFirebaseBackend;
  bool get isLoading => _isLoading;
  String? get error => _error;
  List<PhysicalDevice> get devices =>
      List<PhysicalDevice>.unmodifiable(_devices);
  String get searchQuery => _searchQuery;
  ScaleDeviceType? get typeFilter => _typeFilter;
  DeviceClaimStatus? get statusFilter => _statusFilter;

  ProvisionedDeviceResult? sessionQrFor(String deviceId) =>
      _sessionQrByDeviceId[deviceId];

  List<PhysicalDevice> get filteredDevices {
    final q = _searchQuery.trim().toLowerCase();
    return _devices.where((d) {
      if (_typeFilter != null && d.deviceType != _typeFilter) {
        return false;
      }
      if (_statusFilter != null && d.claimStatus != _statusFilter) {
        return false;
      }
      if (q.isNotEmpty) {
        final matchId = d.deviceId.toLowerCase().contains(q);
        final matchSerial = d.serialNumber.toLowerCase().contains(q);
        final matchLabel = (d.inventoryLabel ?? '').toLowerCase().contains(q);
        final matchModel = d.hardwareModel.toLowerCase().contains(q);
        if (!matchId && !matchSerial && !matchLabel && !matchModel) {
          return false;
        }
      }
      return true;
    }).toList();
  }

  Future<bool> refreshAdminStatus() async {
    _isCheckingAdmin = true;
    notifyListeners();
    try {
      _isAdmin = await _adminAuth.isAuthorizedAdmin();
      if (!_isAdmin) {
        _devices = <PhysicalDevice>[];
      }
      return _isAdmin;
    } finally {
      _isCheckingAdmin = false;
      notifyListeners();
    }
  }

  void setSearchQuery(String query) {
    _searchQuery = query;
    notifyListeners();
  }

  void setTypeFilter(ScaleDeviceType? type) {
    _typeFilter = type;
    notifyListeners();
  }

  void setStatusFilter(DeviceClaimStatus? status) {
    _statusFilter = status;
    notifyListeners();
  }

  Future<void> loadInventory() async {
    _isLoading = true;
    _error = null;
    notifyListeners();
    try {
      _devices = await _provisioning.fetchAllProvisionedDevices();
      _isAdmin = true;
    } on DeviceProvisioningException catch (e) {
      if (e.code == DeviceProvisioningErrorCode.unauthorized) {
        _isAdmin = false;
        _devices = <PhysicalDevice>[];
      }
      _error = e.message;
    } catch (_) {
      _error = 'Failed to load provisioned device inventory.';
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<bool> loginFirebaseAdmin({
    required String email,
    required String password,
  }) async {
    _error = null;
    try {
      await _adminAuth.signInFirebaseAdmin(email: email, password: password);
      _isAdmin = true;
      await loadInventory();
      return true;
    } on AdminAuthException catch (e) {
      _isAdmin = false;
      _error = e.message;
      notifyListeners();
      return false;
    } catch (_) {
      _isAdmin = false;
      _error = 'Failed to sign in as Firebase administrator. Please try again.';
      notifyListeners();
      return false;
    }
  }

  Future<bool> loginDebugAdmin({
    required String email,
    required String password,
  }) async {
    _error = null;
    final ok = _adminAuth.signInDebugAdmin(email: email, password: password);
    if (!ok) {
      _isAdmin = false;
      notifyListeners();
      return false;
    }
    _isAdmin = true;
    await loadInventory();
    return true;
  }

  Future<void> logoutAdmin() async {
    await _adminAuth.signOutAdmin();
    clearSession();
  }

  Future<ProvisionedDeviceResult> provisionDevice({
    String? customDeviceId,
    required String inventoryLabel,
    required ScaleDeviceType deviceType,
    String? hardwareModel,
    String hardwareVersion = '1.0',
    required String serialNumber,
    required int gangCount,
    String? firmwareVersion,
    String? hardwareNotes,
    DeviceCapabilities? capabilities,
    required Map<String, GangSpec> gangSpecs,
    bool requireSensorUids = false,
  }) async {
    final result = await _provisioning.provisionDevice(
      customDeviceId: customDeviceId,
      inventoryLabel: inventoryLabel,
      deviceType: deviceType,
      hardwareModel: hardwareModel,
      hardwareVersion: hardwareVersion,
      serialNumber: serialNumber,
      gangCount: gangCount,
      firmwareVersion: firmwareVersion,
      hardwareNotes: hardwareNotes,
      capabilities: capabilities,
      gangSpecs: gangSpecs,
      requireSensorUids: requireSensorUids,
    );
    _sessionQrByDeviceId[result.device.deviceId] = result;
    _devices = <PhysicalDevice>[result.device, ..._devices];
    notifyListeners();
    return result;
  }

  Future<PhysicalDevice> editDevice({
    required PhysicalDevice existing,
    required String inventoryLabel,
    required ScaleDeviceType deviceType,
    String? hardwareModel,
    String hardwareVersion = '1.0',
    required String serialNumber,
    required int gangCount,
    String? firmwareVersion,
    String? hardwareNotes,
    DeviceCapabilities? capabilities,
    required Map<String, GangSpec> gangSpecs,
    bool requireSensorUids = false,
  }) async {
    final updated = await _provisioning.updateProvisionedDevice(
      existing: existing,
      inventoryLabel: inventoryLabel,
      deviceType: deviceType,
      hardwareModel: hardwareModel,
      hardwareVersion: hardwareVersion,
      serialNumber: serialNumber,
      gangCount: gangCount,
      firmwareVersion: firmwareVersion,
      hardwareNotes: hardwareNotes,
      capabilities: capabilities,
      gangSpecs: gangSpecs,
      requireSensorUids: requireSensorUids,
    );
    _devices = _devices
        .map((d) => d.deviceId == updated.deviceId ? updated : d)
        .toList();
    final cachedQr = _sessionQrByDeviceId[updated.deviceId];
    if (cachedQr != null) {
      _sessionQrByDeviceId[updated.deviceId] = ProvisionedDeviceResult(
        device: updated,
        claimQrUri: cachedQr.claimQrUri,
        provisionedAt: cachedQr.provisionedAt,
        persistedToFirebase: cachedQr.persistedToFirebase,
      );
    }
    notifyListeners();
    return updated;
  }

  Future<void> deleteDevice(PhysicalDevice device) async {
    await _provisioning.deleteProvisionedDevice(device);
    _devices = _devices.where((d) => d.deviceId != device.deviceId).toList();
    _sessionQrByDeviceId.remove(device.deviceId);
    notifyListeners();
  }

  Future<PhysicalDevice> disableDevice(PhysicalDevice device) =>
      _updateStatus(device, DeviceClaimStatus.disabled);

  Future<PhysicalDevice> enableDevice(PhysicalDevice device) =>
      _updateStatus(device, DeviceClaimStatus.unclaimed);

  Future<PhysicalDevice> revokeDevice(PhysicalDevice device) =>
      _updateStatus(device, DeviceClaimStatus.revoked);

  Future<PhysicalDevice> _updateStatus(
    PhysicalDevice device,
    DeviceClaimStatus targetStatus,
  ) async {
    final updated = await _provisioning.updateDeviceStatus(
      device: device,
      targetStatus: targetStatus,
    );
    _devices = _devices
        .map((d) => d.deviceId == updated.deviceId ? updated : d)
        .toList();
    final cachedQr = _sessionQrByDeviceId[updated.deviceId];
    if (cachedQr != null) {
      if (targetStatus == DeviceClaimStatus.revoked) {
        _sessionQrByDeviceId.remove(updated.deviceId);
      } else {
        _sessionQrByDeviceId[updated.deviceId] = ProvisionedDeviceResult(
          device: updated,
          claimQrUri: cachedQr.claimQrUri,
          provisionedAt: cachedQr.provisionedAt,
          persistedToFirebase: cachedQr.persistedToFirebase,
        );
      }
    }
    notifyListeners();
    return updated;
  }

  Future<File> exportQrLabel({
    required PhysicalDevice device,
    required String claimQrUri,
    Directory? outputDirOverride,
    bool share = true,
  }) {
    return _exporter.exportAndShareLabel(
      device: device,
      claimQrUri: claimQrUri,
      outputDirOverride: outputDirOverride,
      share: share,
    );
  }

  PhysicalDevice? findById(String deviceId) {
    for (final d in _devices) {
      if (d.deviceId == deviceId) return d;
    }
    return null;
  }

  void clearSession() {
    _isAdmin = false;
    _isCheckingAdmin = false;
    _isLoading = false;
    _error = null;
    _devices = <PhysicalDevice>[];
    _sessionQrByDeviceId.clear();
    _searchQuery = '';
    _typeFilter = null;
    _statusFilter = null;
    notifyListeners();
  }
}
