import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/sync_queue_item.dart';
import '../services/sync_manager.dart';

/// Exposes connectivity and synchronization status reactively to the UI.
class SyncStatusProvider extends ChangeNotifier {
  SyncStatusProvider({required SyncManager syncManager})
    : _syncManager = syncManager,
      _status = syncManager.currentStatus {
    _sub = _syncManager.statusStream.listen((snapshot) {
      _status = snapshot;
      notifyListeners();
    });
  }

  final SyncManager _syncManager;
  StreamSubscription<SyncStatusSnapshot>? _sub;
  SyncStatusSnapshot _status;

  SyncStatusSnapshot get status => _status;
  AppSyncState get state => _status.state;
  bool get isOnline => _status.state == AppSyncState.online;
  bool get isOffline => _status.state == AppSyncState.offline;
  bool get isSyncing => _status.state == AppSyncState.syncing;
  bool get hasError => _status.state == AppSyncState.syncError;
  bool get isDemoMode => _status.state == AppSyncState.demoMode;
  int get pendingCount => _status.pendingCount;
  int get failedCount => _status.failedCount;
  String? get lastError => _status.lastError;
  DateTime? get lastSyncedAt => _status.lastSyncedAt;
  DataOrigin get dataOrigin => _status.dataOrigin;

  Future<void> syncNow() => _syncManager.syncPendingOperations();

  @override
  void dispose() {
    _sub?.cancel();
    _sub = null;
    super.dispose();
  }
}
