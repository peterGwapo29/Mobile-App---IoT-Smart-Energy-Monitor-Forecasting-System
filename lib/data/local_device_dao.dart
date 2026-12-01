import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../models/device_capabilities_model.dart';
import '../models/gang_model.dart';
import '../models/household_device_model.dart';
import '../models/pending_registration_model.dart';
import '../models/physical_device_model.dart';
import '../models/room_model.dart';
import '../models/sync_queue_item.dart';
import '../models/voice_command_models.dart';
import 'local_database.dart';

/// Transactional SQLite Data Access Object mapping relational tables to
/// existing ScaleVision domain models.
class LocalDeviceDao {
  LocalDeviceDao(this._database);

  final LocalDatabase _database;

  Database? get _db {
    final database = _database.db;
    if (!_database.isAvailable || database == null || !database.isOpen) {
      return null;
    }
    return database;
  }

  // ---------------------------------------------------------------------------
  // Devices, Gangs & Telemetry
  // ---------------------------------------------------------------------------

  Future<void> upsertPhysicalDevice(
    PhysicalDevice device, {
    int? syncedAt,
  }) async {
    final db = _db;
    if (db == null) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final caps = device.capabilities;

    await db.transaction((txn) async {
      await txn.rawInsert(
        '''
        INSERT INTO devices (
          device_id, serial_number, device_type, model, hardware_version,
          inventory_label, gang_count, claim_status, owner_house_id, claimed_at,
          capabilities_json, created_at, updated_at, synced_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(device_id) DO UPDATE SET
          serial_number = excluded.serial_number,
          device_type = excluded.device_type,
          model = excluded.model,
          hardware_version = excluded.hardware_version,
          inventory_label = COALESCE(excluded.inventory_label, devices.inventory_label),
          gang_count = excluded.gang_count,
          claim_status = excluded.claim_status,
          owner_house_id = excluded.owner_house_id,
          claimed_at = excluded.claimed_at,
          capabilities_json = excluded.capabilities_json,
          created_at = CASE
            WHEN excluded.created_at > 0 THEN excluded.created_at
            ELSE devices.created_at
          END,
          updated_at = excluded.updated_at,
          synced_at = COALESCE(excluded.synced_at, devices.synced_at)
        ''',
        <Object?>[
          device.deviceId,
          device.serialNumber,
          device.deviceType.wireValue,
          device.hardwareModel,
          device.hardwareVersion,
          device.inventoryLabel,
          device.gangCount,
          device.claimStatus.wireValue,
          device.ownerHouseId,
          device.claimedAt,
          jsonEncode(caps.toMap()),
          device.createdAt ?? 0,
          now,
          syncedAt,
        ],
      );

      for (final spec in device.orderedGangSpecs) {
        await txn.rawInsert(
          '''
          INSERT INTO gangs (
            gang_id, device_id, gang_index, label, sensor_type, sensor_channel,
            monitoring_serial_number, has_relay, has_monitoring, has_voltage,
            has_current, has_power, has_energy, has_power_factor, has_frequency,
            updated_at, synced_at
          ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
          ON CONFLICT(device_id, gang_id) DO UPDATE SET
            gang_index = excluded.gang_index,
            sensor_type = excluded.sensor_type,
            sensor_channel = excluded.sensor_channel,
            monitoring_serial_number = COALESCE(
              excluded.monitoring_serial_number,
              gangs.monitoring_serial_number
            ),
            has_relay = excluded.has_relay,
            has_monitoring = excluded.has_monitoring,
            has_voltage = excluded.has_voltage,
            has_current = excluded.has_current,
            has_power = excluded.has_power,
            has_energy = excluded.has_energy,
            has_power_factor = excluded.has_power_factor,
            has_frequency = excluded.has_frequency,
            updated_at = excluded.updated_at,
            synced_at = COALESCE(excluded.synced_at, gangs.synced_at)
          ''',
          <Object?>[
            spec.gangId,
            device.deviceId,
            spec.gangNumber,
            (spec.gangName != null && spec.gangName!.trim().isNotEmpty)
                ? spec.gangName!.trim()
                : 'Gang ${spec.gangNumber}',
            spec.sensorType.wireValue,
            spec.sensorChannel,
            spec.monitoringSerialNumber,
            spec.hasRelay ? 1 : 0,
            spec.hasMonitoring ? 1 : 0,
            (spec.hasMonitoring && caps.voltageMonitoring) ? 1 : 0,
            (spec.hasMonitoring && caps.currentMonitoring) ? 1 : 0,
            (spec.hasMonitoring && caps.activePowerMonitoring) ? 1 : 0,
            (spec.hasMonitoring && caps.energyMonitoring) ? 1 : 0,
            (spec.hasMonitoring && caps.powerFactorMonitoring) ? 1 : 0,
            (spec.hasMonitoring && caps.frequencyMonitoring) ? 1 : 0,
            now,
            syncedAt,
          ],
        );
      }
    });
  }

  Future<void> upsertDeviceRuntime(
    DeviceRuntime runtime, {
    int? syncedAt,
  }) async {
    final db = _db;
    if (db == null) return;
    final now = DateTime.now().millisecondsSinceEpoch;

    await db.transaction((txn) async {
      await _ensureDeviceRowExists(txn, runtime.deviceId, now);
      await txn.update(
        'devices',
        <String, Object?>{
          'online_status': runtime.online ? 1 : 0,
          'last_seen': runtime.lastSeen,
          'firmware_version': runtime.firmwareVersion,
          'updated_at': now,
          'synced_at': ?syncedAt,
        },
        where: 'device_id = ?',
        whereArgs: <Object?>[runtime.deviceId],
      );

      for (final gang in runtime.gangs.values) {
        final parsedIdx = _parseGangIndex(gang.gangId);
        await txn.rawInsert(
          '''
          INSERT INTO gangs (
            gang_id, device_id, gang_index, label, sensor_type,
            has_relay, has_monitoring, relay_cmd, relay_state, updated_at, synced_at
          ) VALUES (?, ?, ?, ?, 'none', 1, ?, ?, ?, ?, ?)
          ON CONFLICT(device_id, gang_id) DO UPDATE SET
            relay_cmd = excluded.relay_cmd,
            relay_state = excluded.relay_state,
            has_monitoring = CASE
              WHEN excluded.has_monitoring = 1 THEN 1
              ELSE gangs.has_monitoring
            END,
            updated_at = excluded.updated_at,
            synced_at = COALESCE(excluded.synced_at, gangs.synced_at)
          ''',
          <Object?>[
            gang.gangId,
            runtime.deviceId,
            parsedIdx,
            'Gang $parsedIdx',
            gang.telemetry != null ? 1 : 0,
            gang.relayCmd ? 1 : 0,
            gang.relayState == null ? null : (gang.relayState! ? 1 : 0),
            now,
            syncedAt,
          ],
        );

        final telemetry = gang.telemetry;
        if (telemetry != null) {
          await txn.rawInsert(
            '''
            INSERT INTO telemetry_cache (
              device_id, gang_id, voltage, current, active_power, energy_kwh,
              power_factor, frequency, recorded_at, synced_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(device_id, gang_id) DO UPDATE SET
              voltage = excluded.voltage,
              current = excluded.current,
              active_power = excluded.active_power,
              energy_kwh = excluded.energy_kwh,
              power_factor = excluded.power_factor,
              frequency = excluded.frequency,
              recorded_at = excluded.recorded_at,
              synced_at = COALESCE(excluded.synced_at, telemetry_cache.synced_at)
            ''',
            <Object?>[
              runtime.deviceId,
              gang.gangId,
              telemetry.voltage,
              telemetry.current,
              telemetry.powerWatts,
              telemetry.energyKwh,
              telemetry.powerFactor,
              telemetry.frequency,
              telemetry.timestamp > 0 ? telemetry.timestamp : now,
              syncedAt,
            ],
          );
        }
      }
    });
  }

  Future<void> upsertHouseholdDevice(
    String householdId,
    HouseholdDevice assignment, {
    int? updatedAt,
    int? syncedAt,
    String dataSource = 'local_cache',
  }) async {
    final db = _db;
    if (db == null) return;
    final now = updatedAt ?? DateTime.now().millisecondsSinceEpoch;

    await db.transaction((txn) async {
      await _ensureDeviceRowExists(txn, assignment.deviceId, now);

      String? safeRoomId = assignment.roomId;
      if (safeRoomId != null && safeRoomId.isNotEmpty) {
        final roomExists = await txn.query(
          'rooms',
          columns: <String>['room_id'],
          where: 'household_id = ? AND room_id = ?',
          whereArgs: <Object?>[householdId, safeRoomId],
          limit: 1,
        );
        if (roomExists.isEmpty) {
          safeRoomId = null;
        }
      }

      await txn.rawInsert(
        '''
        INSERT INTO household_devices (
          device_id, household_id, display_name, room_id, linked_at,
          updated_at, synced_at, data_source, voice_commands_enabled
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(household_id, device_id) DO UPDATE SET
          display_name = excluded.display_name,
          room_id = excluded.room_id,
          linked_at = excluded.linked_at,
          updated_at = excluded.updated_at,
          synced_at = COALESCE(excluded.synced_at, household_devices.synced_at),
          data_source = excluded.data_source,
          voice_commands_enabled = excluded.voice_commands_enabled
        ''',
        <Object?>[
          assignment.deviceId,
          householdId,
          assignment.customName,
          safeRoomId,
          assignment.registeredAt,
          now,
          syncedAt,
          dataSource,
          assignment.voiceCommandsEnabled ? 1 : 0,
        ],
      );

      for (final gang in assignment.gangs.values) {
        final parsedIdx = _parseGangIndex(gang.gangId);
        await txn.rawInsert(
          '''
          INSERT INTO gangs (
            gang_id, device_id, gang_index, label, room_label, appliance_type,
            sensor_type, has_relay, has_monitoring, legacy_relay_path,
            alert_threshold_watts, is_hidden, sort_order, updated_at, synced_at
          ) VALUES (?, ?, ?, ?, ?, ?, 'none', 1, 0, ?, ?, ?, ?, ?, ?)
          ON CONFLICT(device_id, gang_id) DO UPDATE SET
            label = excluded.label,
            room_label = excluded.room_label,
            appliance_type = excluded.appliance_type,
            legacy_relay_path = excluded.legacy_relay_path,
            alert_threshold_watts = excluded.alert_threshold_watts,
            is_hidden = excluded.is_hidden,
            sort_order = excluded.sort_order,
            updated_at = excluded.updated_at,
            synced_at = COALESCE(excluded.synced_at, gangs.synced_at)
          ''',
          <Object?>[
            gang.gangId,
            assignment.deviceId,
            parsedIdx,
            gang.customName,
            gang.roomLabel,
            gang.applianceType,
            gang.legacyRelayPath,
            gang.alertThresholdWatts,
            gang.isHidden ? 1 : 0,
            gang.sortOrder,
            now,
            syncedAt,
          ],
        );
      }
    });
  }

  Future<void> deleteHouseholdDevice(
    String householdId,
    String deviceId,
  ) async {
    final db = _db;
    if (db == null) return;
    await db.delete(
      'household_devices',
      where: 'household_id = ? AND device_id = ?',
      whereArgs: <Object?>[householdId, deviceId],
    );
  }

  Future<int?> getHouseholdDeviceUpdatedAt(
    String householdId,
    String deviceId,
  ) async {
    final db = _db;
    if (db == null) return null;
    final rows = await db.query(
      'household_devices',
      columns: <String>['updated_at'],
      where: 'household_id = ? AND device_id = ?',
      whereArgs: <Object?>[householdId, deviceId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return (rows.first['updated_at'] as num?)?.toInt();
  }

  Future<PhysicalDevice?> getPhysicalDevice(String deviceId) async {
    final db = _db;
    if (db == null) return null;
    final deviceRows = await db.query(
      'devices',
      where: 'device_id = ?',
      whereArgs: <Object?>[deviceId],
      limit: 1,
    );
    if (deviceRows.isEmpty) return null;

    final row = deviceRows.first;
    final gangRows = await db.query(
      'gangs',
      where: 'device_id = ?',
      whereArgs: <Object?>[deviceId],
      orderBy: 'gang_index ASC, gang_id ASC',
    );
    return _mapPhysicalDevice(row, gangRows);
  }

  Future<List<RegisteredDeviceView>> getHouseholdDevices(
    String householdId,
  ) async {
    final db = _db;
    if (db == null) return <RegisteredDeviceView>[];

    final hdRows = await db.query(
      'household_devices',
      where: 'household_id = ?',
      whereArgs: <Object?>[householdId],
      orderBy: 'display_name ASC',
    );
    if (hdRows.isEmpty) return <RegisteredDeviceView>[];

    final views = <RegisteredDeviceView>[];
    for (final hdRow in hdRows) {
      final deviceId = hdRow['device_id'].toString();
      final devRows = await db.query(
        'devices',
        where: 'device_id = ?',
        whereArgs: <Object?>[deviceId],
        limit: 1,
      );
      final gangRows = await db.query(
        'gangs',
        where: 'device_id = ?',
        whereArgs: <Object?>[deviceId],
        orderBy: 'gang_index ASC, gang_id ASC',
      );
      final telemetryRows = await db.query(
        'telemetry_cache',
        where: 'device_id = ?',
        whereArgs: <Object?>[deviceId],
      );

      final telemetryByGang = <String, GangTelemetry>{};
      for (final tRow in telemetryRows) {
        final gangId = tRow['gang_id'].toString();
        telemetryByGang[gangId] = GangTelemetry(
          voltage: ((tRow['voltage'] as num?) ?? 0).toDouble(),
          current: ((tRow['current'] as num?) ?? 0).toDouble(),
          powerWatts: ((tRow['active_power'] as num?) ?? 0).toDouble(),
          energyKwh: ((tRow['energy_kwh'] as num?) ?? 0).toDouble(),
          powerFactor: (tRow['power_factor'] as num?)?.toDouble(),
          frequency: (tRow['frequency'] as num?)?.toDouble(),
          timestamp: ((tRow['recorded_at'] as num?) ?? 0).toInt(),
        );
      }

      final gangConfigs = <String, GangConfig>{};
      final gangRuntimes = <String, GangRuntime>{};
      for (final gRow in gangRows) {
        final gangId = gRow['gang_id'].toString();
        gangConfigs[gangId] = GangConfig(
          gangId: gangId,
          customName: (gRow['label'] ?? gangId).toString(),
          roomLabel: gRow['room_label']?.toString(),
          applianceType: gRow['appliance_type']?.toString(),
          legacyRelayPath: gRow['legacy_relay_path']?.toString(),
          alertThresholdWatts: (gRow['alert_threshold_watts'] as num?)
              ?.toDouble(),
          isHidden: ((gRow['is_hidden'] as num?)?.toInt() ?? 0) == 1,
          sortOrder: (gRow['sort_order'] as num?)?.toInt(),
        );

        final relayStateRaw = gRow['relay_state'] as num?;
        gangRuntimes[gangId] = GangRuntime(
          gangId: gangId,
          relayCmd: ((gRow['relay_cmd'] as num?)?.toInt() ?? 0) == 1,
          relayState: relayStateRaw == null ? null : relayStateRaw.toInt() == 1,
          telemetry: telemetryByGang[gangId],
        );
      }

      final assignment = HouseholdDevice(
        deviceId: deviceId,
        customName: (hdRow['display_name'] ?? deviceId).toString(),
        roomId: hdRow['room_id']?.toString(),
        registeredAt: ((hdRow['linked_at'] as num?) ?? 0).toInt(),
        voiceCommandsEnabled:
            ((hdRow['voice_commands_enabled'] as num?)?.toInt() ?? 0) == 1,
        gangs: gangConfigs,
      );

      PhysicalDevice? physical;
      DeviceRuntime? runtime;
      if (devRows.isNotEmpty) {
        final dRow = devRows.first;
        physical = _mapPhysicalDevice(dRow, gangRows);
        runtime = DeviceRuntime(
          deviceId: deviceId,
          online: ((dRow['online_status'] as num?)?.toInt() ?? 0) == 1,
          lastSeen: ((dRow['last_seen'] as num?)?.toInt() ?? 0),
          firmwareVersion: dRow['firmware_version']?.toString(),
          gangs: gangRuntimes,
        );
      }

      views.add(
        RegisteredDeviceView(
          assignment: assignment,
          physical: physical,
          runtime: runtime,
        ),
      );
    }
    return views;
  }

  Future<GangTelemetry?> getTelemetryForGang(
    String deviceId,
    String gangId,
  ) async {
    final db = _db;
    if (db == null) return null;
    final rows = await db.query(
      'telemetry_cache',
      where: 'device_id = ? AND gang_id = ?',
      whereArgs: <Object?>[deviceId, gangId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    final row = rows.first;
    return GangTelemetry(
      voltage: ((row['voltage'] as num?) ?? 0).toDouble(),
      current: ((row['current'] as num?) ?? 0).toDouble(),
      powerWatts: ((row['active_power'] as num?) ?? 0).toDouble(),
      energyKwh: ((row['energy_kwh'] as num?) ?? 0).toDouble(),
      powerFactor: (row['power_factor'] as num?)?.toDouble(),
      frequency: (row['frequency'] as num?)?.toDouble(),
      timestamp: ((row['recorded_at'] as num?) ?? 0).toInt(),
    );
  }

  // ---------------------------------------------------------------------------
  // Rooms
  // ---------------------------------------------------------------------------

  Future<void> upsertRoom(
    String householdId,
    RoomModel room, {
    int? updatedAt,
    int? syncedAt,
    String dataSource = 'local_cache',
  }) async {
    final db = _db;
    if (db == null) return;
    final now = updatedAt ?? DateTime.now().millisecondsSinceEpoch;
    await db.rawInsert(
      '''
      INSERT INTO rooms (
        room_id, household_id, name, created_at, updated_at, synced_at, data_source
      ) VALUES (?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT(household_id, room_id) DO UPDATE SET
        name = excluded.name,
        updated_at = excluded.updated_at,
        synced_at = COALESCE(excluded.synced_at, rooms.synced_at),
        data_source = excluded.data_source
      ''',
      <Object?>[
        room.roomId,
        householdId,
        room.name,
        room.createdAt,
        now,
        syncedAt,
        dataSource,
      ],
    );
  }

  Future<void> deleteRoom(String householdId, String roomId) async {
    final db = _db;
    if (db == null) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    await db.transaction((txn) async {
      await txn.update(
        'household_devices',
        <String, Object?>{'room_id': null, 'updated_at': now},
        where: 'household_id = ? AND room_id = ?',
        whereArgs: <Object?>[householdId, roomId],
      );
      await txn.delete(
        'rooms',
        where: 'household_id = ? AND room_id = ?',
        whereArgs: <Object?>[householdId, roomId],
      );
    });
  }

  Future<List<RoomModel>> getRooms(String householdId) async {
    final db = _db;
    if (db == null) return <RoomModel>[];
    final rows = await db.query(
      'rooms',
      where: 'household_id = ?',
      whereArgs: <Object?>[householdId],
      orderBy: 'name ASC',
    );
    return rows
        .map(
          (row) => RoomModel(
            roomId: row['room_id'].toString(),
            name: (row['name'] ?? '').toString(),
            createdAt: ((row['created_at'] as num?) ?? 0).toInt(),
          ),
        )
        .toList();
  }

  Future<int?> getRoomUpdatedAt(String householdId, String roomId) async {
    final db = _db;
    if (db == null) return null;
    final rows = await db.query(
      'rooms',
      columns: <String>['updated_at'],
      where: 'household_id = ? AND room_id = ?',
      whereArgs: <Object?>[householdId, roomId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return (rows.first['updated_at'] as num?)?.toInt();
  }

  // ---------------------------------------------------------------------------
  // Sync Queue
  // ---------------------------------------------------------------------------

  /// Inserts a new pending sync item or coalesces with an existing active
  /// (`pending` / `failed`) item targeting the same entity, preventing
  /// duplicate queue writes.
  Future<int?> enqueueOrCoalesce(SyncQueueItem item) async {
    final db = _db;
    if (db == null) return null;

    return db.transaction<int?>((txn) async {
      final existing = await txn.query(
        'sync_queue',
        where:
            'household_id = ? AND entity_type = ? AND entity_id = ? AND status IN (?, ?)',
        whereArgs: <Object?>[
          item.householdId,
          item.entityType,
          item.entityId,
          SyncOperationStatus.pending.wireValue,
          SyncOperationStatus.failed.wireValue,
        ],
        limit: 1,
      );

      if (existing.isNotEmpty) {
        final existingId = (existing.first['id'] as num).toInt();
        await txn.update(
          'sync_queue',
          <String, Object?>{
            'operation_type': item.operationType.wireValue,
            'payload': jsonEncode(item.payload),
            'status': SyncOperationStatus.pending.wireValue,
            'updated_at': item.updatedAt,
            'last_error': null,
            'idempotency_key': item.idempotencyKey,
          },
          where: 'id = ?',
          whereArgs: <Object?>[existingId],
        );
        return existingId;
      }

      return txn.insert(
        'sync_queue',
        item.toDbMap(),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    });
  }

  Future<bool> hasActivePendingOperation({
    required String householdId,
    required String entityType,
    required String entityId,
  }) async {
    final db = _db;
    if (db == null) return false;
    final rows = await db.query(
      'sync_queue',
      columns: <String>['id'],
      where:
          'household_id = ? AND entity_type = ? AND entity_id = ? AND status IN (?, ?, ?)',
      whereArgs: <Object?>[
        householdId,
        entityType,
        entityId,
        SyncOperationStatus.pending.wireValue,
        SyncOperationStatus.inProgress.wireValue,
        SyncOperationStatus.failed.wireValue,
      ],
      limit: 1,
    );
    return rows.isNotEmpty;
  }

  Future<List<SyncQueueItem>> getEligibleOperations({
    int maxRetries = 5,
  }) async {
    final db = _db;
    if (db == null) return <SyncQueueItem>[];
    final rows = await db.query(
      'sync_queue',
      where: 'status IN (?, ?) AND retry_count < ?',
      whereArgs: <Object?>[
        SyncOperationStatus.pending.wireValue,
        SyncOperationStatus.failed.wireValue,
        maxRetries,
      ],
      orderBy: 'created_at ASC, id ASC',
    );
    return rows.map(SyncQueueItem.fromDbMap).toList();
  }

  Future<List<SyncQueueItem>> getAllQueueItems() async {
    final db = _db;
    if (db == null) return <SyncQueueItem>[];
    final rows = await db.query(
      'sync_queue',
      orderBy: 'created_at ASC, id ASC',
    );
    return rows.map(SyncQueueItem.fromDbMap).toList();
  }

  Future<({int pending, int failed})> getQueueCounts({
    int maxRetries = 5,
  }) async {
    final db = _db;
    if (db == null) return (pending: 0, failed: 0);
    final pendingRows = await db.rawQuery(
      'SELECT COUNT(*) AS cnt FROM sync_queue WHERE status IN (?, ?) OR (status = ? AND retry_count < ?)',
      <Object?>[
        SyncOperationStatus.pending.wireValue,
        SyncOperationStatus.inProgress.wireValue,
        SyncOperationStatus.failed.wireValue,
        maxRetries,
      ],
    );
    final failedRows = await db.rawQuery(
      'SELECT COUNT(*) AS cnt FROM sync_queue WHERE status = ? OR (status = ? AND retry_count >= ?)',
      <Object?>[
        SyncOperationStatus.permanentError.wireValue,
        SyncOperationStatus.failed.wireValue,
        maxRetries,
      ],
    );
    final pending = (pendingRows.first['cnt'] as num?)?.toInt() ?? 0;
    final failed = (failedRows.first['cnt'] as num?)?.toInt() ?? 0;
    return (pending: pending, failed: failed);
  }

  Future<void> markInProgress(int id) async {
    final db = _db;
    if (db == null) return;
    await db.update(
      'sync_queue',
      <String, Object?>{
        'status': SyncOperationStatus.inProgress.wireValue,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      },
      where: 'id = ?',
      whereArgs: <Object?>[id],
    );
  }

  Future<void> markCompleted(int id) async {
    final db = _db;
    if (db == null) return;
    await db.update(
      'sync_queue',
      <String, Object?>{
        'status': SyncOperationStatus.completed.wireValue,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
        'last_error': null,
      },
      where: 'id = ?',
      whereArgs: <Object?>[id],
    );
  }

  Future<void> markFailed(
    int id,
    String error, {
    bool permanent = false,
  }) async {
    final db = _db;
    if (db == null) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final nextStatus = permanent
        ? SyncOperationStatus.permanentError.wireValue
        : SyncOperationStatus.failed.wireValue;
    await db.rawUpdate(
      'UPDATE sync_queue SET status = ?, retry_count = retry_count + 1, updated_at = ?, last_error = ? WHERE id = ?',
      <Object?>[nextStatus, now, error, id],
    );
  }

  /// Recovers operations left in `in_progress` if the app exited mid-sync.
  Future<int> resetInterruptedInProgress() async {
    final db = _db;
    if (db == null) return 0;
    return db.update(
      'sync_queue',
      <String, Object?>{
        'status': SyncOperationStatus.pending.wireValue,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      },
      where: 'status = ?',
      whereArgs: <Object?>[SyncOperationStatus.inProgress.wireValue],
    );
  }

  // ---------------------------------------------------------------------------
  // Internal mapping helpers
  // ---------------------------------------------------------------------------

  Future<void> _ensureDeviceRowExists(
    DatabaseExecutor txn,
    String deviceId,
    int now,
  ) async {
    await txn.insert('devices', <String, Object?>{
      'device_id': deviceId,
      'serial_number': '',
      'device_type': 'unknown',
      'model': '',
      'hardware_version': '',
      'gang_count': 0,
      'claim_status': 'unknown',
      'online_status': 0,
      'last_seen': 0,
      'capabilities_json': '{}',
      'created_at': 0,
      'updated_at': now,
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
  }

  PhysicalDevice? _mapPhysicalDevice(
    Map<String, Object?> row,
    List<Map<String, Object?>> gangRows,
  ) {
    final typeRaw = (row['device_type'] ?? 'unknown').toString();
    final gangCount = ((row['gang_count'] as num?) ?? 0).toInt();
    // Placeholder device rows created only to satisfy FKs before physical
    // registry metadata is cached should map to null.
    if (typeRaw == 'unknown' && gangCount == 0) {
      return null;
    }

    final capsRaw = row['capabilities_json']?.toString() ?? '{}';
    final decodedCaps = jsonDecode(capsRaw);
    final caps = DeviceCapabilities.fromMap(
      decodedCaps is Map ? decodedCaps.cast<dynamic, dynamic>() : null,
    );

    final specs = <String, GangSpec>{};
    for (final gRow in gangRows) {
      final gangId = gRow['gang_id'].toString();
      specs[gangId] = GangSpec(
        gangId: gangId,
        gangNumber: ((gRow['gang_index'] as num?) ?? 1).toInt(),
        hasRelay: ((gRow['has_relay'] as num?)?.toInt() ?? 0) == 1,
        hasMonitoring: ((gRow['has_monitoring'] as num?)?.toInt() ?? 0) == 1,
        sensorType: GangSensorType.fromString(gRow['sensor_type']?.toString()),
        sensorChannel: gRow['sensor_channel']?.toString(),
        monitoringSerialNumber: gRow['monitoring_serial_number']?.toString(),
      );
    }

    return PhysicalDevice(
      deviceId: row['device_id'].toString(),
      serialNumber: (row['serial_number'] ?? '').toString(),
      deviceType: ScaleDeviceType.fromString(typeRaw),
      hardwareModel: (row['model'] ?? '').toString(),
      hardwareVersion: (row['hardware_version'] ?? '').toString(),
      gangCount: gangCount,
      claimStatus: DeviceClaimStatus.fromString(
        row['claim_status']?.toString(),
      ),
      ownerHouseId: row['owner_house_id']?.toString(),
      claimedAt: (row['claimed_at'] as num?)?.toInt(),
      createdAt: (row['created_at'] as num?)?.toInt(),
      inventoryLabel: row['inventory_label']?.toString(),
      capabilities: caps,
      gangSpecs: specs,
    );
  }

  int _parseGangIndex(String gangId) {
    final match = RegExp(r'(\d+)$').firstMatch(gangId);
    if (match != null) {
      return int.tryParse(match.group(1)!) ?? 1;
    }
    return 1;
  }

  // ---------------------------------------------------------------------------
  // Pending QR Registrations (Non-Authoritative Offline Intent)
  // ---------------------------------------------------------------------------

  Future<void> upsertPendingRegistration(PendingRegistration item) async {
    final db = _db;
    if (db == null) return;
    await db.rawInsert(
      '''
      INSERT INTO pending_registrations (
        household_id, device_id, claim_token_hash, type_hint, status,
        created_at, updated_at, last_error
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT(household_id, device_id) DO UPDATE SET
        claim_token_hash = excluded.claim_token_hash,
        type_hint = excluded.type_hint,
        status = excluded.status,
        updated_at = excluded.updated_at,
        last_error = excluded.last_error
      ''',
      <Object?>[
        item.householdId,
        item.deviceId,
        item.claimTokenHash,
        item.typeHint.wireValue,
        item.status.wireValue,
        item.createdAt,
        item.updatedAt,
        item.lastError,
      ],
    );
  }

  Future<List<PendingRegistration>> getPendingRegistrations(
    String householdId,
  ) async {
    final db = _db;
    if (db == null) return <PendingRegistration>[];
    final rows = await db.query(
      'pending_registrations',
      where: 'household_id = ? AND status != ?',
      whereArgs: <Object?>[
        householdId,
        PendingRegistrationStatus.completed.wireValue,
      ],
      orderBy: 'updated_at DESC',
    );
    return rows.map(PendingRegistration.fromDbMap).toList();
  }

  Future<PendingRegistration?> getPendingRegistration(
    String householdId,
    String deviceId,
  ) async {
    final db = _db;
    if (db == null) return null;
    final rows = await db.query(
      'pending_registrations',
      where: 'household_id = ? AND device_id = ?',
      whereArgs: <Object?>[householdId, deviceId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return PendingRegistration.fromDbMap(rows.first);
  }

  Future<void> updatePendingRegistrationStatus({
    required String householdId,
    required String deviceId,
    required PendingRegistrationStatus status,
    String? lastError,
  }) async {
    final db = _db;
    if (db == null) return;
    await db.update(
      'pending_registrations',
      <String, Object?>{
        'status': status.wireValue,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
        'last_error': lastError,
      },
      where: 'household_id = ? AND device_id = ?',
      whereArgs: <Object?>[householdId, deviceId],
    );
  }

  Future<void> deletePendingRegistration(
    String householdId,
    String deviceId,
  ) async {
    final db = _db;
    if (db == null) return;
    await db.delete(
      'pending_registrations',
      where: 'household_id = ? AND device_id = ?',
      whereArgs: <Object?>[householdId, deviceId],
    );
  }

  // ---------------------------------------------------------------------------
  // Offline Relay Command Persistence Helpers (Reuses `gangs` & `sync_queue`)
  // ---------------------------------------------------------------------------

  Future<void> updateLocalGangRelayCmd({
    required String deviceId,
    required String gangId,
    required bool relayCmd,
    required int updatedAt,
  }) async {
    final db = _db;
    if (db == null) return;
    await db.update(
      'gangs',
      <String, Object?>{'relay_cmd': relayCmd ? 1 : 0, 'updated_at': updatedAt},
      where: 'device_id = ? AND gang_id = ?',
      whereArgs: <Object?>[deviceId, gangId],
    );
  }

  Future<List<SyncQueueItem>> getPendingRelayCommands(
    String householdId,
  ) async {
    final db = _db;
    if (db == null) return <SyncQueueItem>[];
    final rows = await db.query(
      'sync_queue',
      where: 'household_id = ? AND entity_type = ? AND status IN (?, ?, ?)',
      whereArgs: <Object?>[
        householdId,
        'relay_command',
        SyncOperationStatus.pending.wireValue,
        SyncOperationStatus.inProgress.wireValue,
        SyncOperationStatus.failed.wireValue,
      ],
      orderBy: 'created_at ASC, id ASC',
    );
    return rows.map(SyncQueueItem.fromDbMap).toList();
  }

  // ---------------------------------------------------------------------------
  // Voice Command History & Control Logs
  // ---------------------------------------------------------------------------

  Future<int?> insertVoiceCommandLog(VoiceCommandLogEntry entry) async {
    final db = _db;
    if (db == null) return null;
    try {
      return await db.insert('voice_command_logs', entry.toDbMap());
    } catch (_) {
      return null;
    }
  }

  Future<List<VoiceCommandLogEntry>> getVoiceCommandLogs(
    String userId, {
    String? deviceId,
    int limit = 50,
  }) async {
    final db = _db;
    if (db == null) return <VoiceCommandLogEntry>[];
    final rows = await db.query(
      'voice_command_logs',
      where: deviceId != null ? 'user_id = ? AND device_id = ?' : 'user_id = ?',
      whereArgs: deviceId != null
          ? <Object?>[userId, deviceId]
          : <Object?>[userId],
      orderBy: 'created_at DESC, id DESC',
      limit: limit,
    );
    return rows.map(VoiceCommandLogEntry.fromDbMap).toList();
  }

  Future<int?> insertControlLog(ControlLogEntry entry) async {
    final db = _db;
    if (db == null) return null;
    try {
      return await db.insert('control_logs', entry.toDbMap());
    } catch (_) {
      return null;
    }
  }

  Future<List<ControlLogEntry>> getControlLogs({
    String? userId,
    String? deviceId,
    int limit = 50,
  }) async {
    final db = _db;
    if (db == null) return <ControlLogEntry>[];
    final whereParts = <String>[];
    final whereArgs = <Object?>[];
    if (userId != null) {
      whereParts.add('user_id = ?');
      whereArgs.add(userId);
    }
    if (deviceId != null) {
      whereParts.add('device_id = ?');
      whereArgs.add(deviceId);
    }
    final rows = await db.query(
      'control_logs',
      where: whereParts.isEmpty ? null : whereParts.join(' AND '),
      whereArgs: whereArgs.isEmpty ? null : whereArgs,
      orderBy: 'executed_at DESC, id DESC',
      limit: limit,
    );
    return rows.map(ControlLogEntry.fromDbMap).toList();
  }
}
