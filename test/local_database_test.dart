import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:myapp/data/local_database.dart';
import 'package:myapp/data/local_device_dao.dart';
import 'package:myapp/models/device_capabilities_model.dart';
import 'package:myapp/models/gang_model.dart';
import 'package:myapp/models/household_device_model.dart';
import 'package:myapp/models/physical_device_model.dart';
import 'package:myapp/models/room_model.dart';
import 'package:myapp/models/sync_queue_item.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
  });

  late Directory tempDir;
  late String dbPath;
  late LocalDatabase localDb;
  late LocalDeviceDao dao;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('scalevision_local_db_');
    dbPath = p.join(tempDir.path, 'test_scalevision.db');
    localDb = LocalDatabase(
      databaseFactoryOverride: databaseFactoryFfi,
      databasePathOverride: dbPath,
    );
    final ok = await localDb.initialize();
    expect(ok, isTrue);
    dao = LocalDeviceDao(localDb);
  });

  tearDown(() async {
    await localDb.close();
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('initializes all 6 tables and enables foreign keys', () async {
    final db = localDb.db!;
    final tables = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%';",
    );
    final names = tables.map((r) => r['name'].toString()).toSet();

    expect(
      names,
      containsAll(<String>{
        'devices',
        'rooms',
        'household_devices',
        'gangs',
        'telemetry_cache',
        'sync_queue',
      }),
    );

    final fkResult = await db.rawQuery('PRAGMA foreign_keys;');
    expect(fkResult.first.values.first, 1);
  });

  test('handles database initialization failure gracefully', () async {
    // Pointing to a directory path as a database file causes openDatabase to fail.
    final failingDb = LocalDatabase(
      databaseFactoryOverride: databaseFactoryFfi,
      databasePathOverride: tempDir.path,
    );
    final ok = await failingDb.initialize();
    expect(ok, isFalse);
    expect(failingDb.isAvailable, isFalse);
    expect(failingDb.initError, isNotNull);

    final safeDao = LocalDeviceDao(failingDb);
    expect(await safeDao.getRooms('house_1'), isEmpty);
  });

  test(
    'supports CRUD for devices, rooms, household_devices, gangs, and telemetry',
    () async {
      const room = RoomModel(
        roomId: 'room_kitchen',
        name: 'Kitchen',
        createdAt: 1000,
      );
      await dao.upsertRoom('house_1', room, updatedAt: 1000, syncedAt: 1000);
      expect((await dao.getRooms('house_1')).single.name, 'Kitchen');

      const physical = PhysicalDevice(
        deviceId: 'SV-SKT2-100',
        serialNumber: 'SN-100',
        deviceType: ScaleDeviceType.socket,
        hardwareModel: 'SV-SKT-2G-PZEM',
        hardwareVersion: '1.0',
        gangCount: 2,
        claimStatus: DeviceClaimStatus.claimed,
        ownerHouseId: 'house_1',
        capabilities: DeviceCapabilities(
          relayControl: true,
          electricityMonitoring: true,
          voltageMonitoring: true,
          currentMonitoring: true,
          activePowerMonitoring: true,
          energyMonitoring: true,
          powerFactorMonitoring: true,
          frequencyMonitoring: true,
        ),
        gangSpecs: <String, GangSpec>{
          'gang_1': GangSpec(
            gangId: 'gang_1',
            gangNumber: 1,
            hasRelay: true,
            hasMonitoring: true,
            sensorType: GangSensorType.pzem004t,
            sensorChannel: 'pzem_1',
          ),
          'gang_2': GangSpec(
            gangId: 'gang_2',
            gangNumber: 2,
            hasRelay: true,
            hasMonitoring: false,
          ),
        },
      );
      await dao.upsertPhysicalDevice(physical, syncedAt: 1000);

      const assignment = HouseholdDevice(
        deviceId: 'SV-SKT2-100',
        customName: 'Kitchen Socket',
        roomId: 'room_kitchen',
        registeredAt: 1100,
        gangs: <String, GangConfig>{
          'gang_1': GangConfig(
            gangId: 'gang_1',
            customName: 'Fridge',
            legacyRelayPath: 'switches/switch_gang_1/relayCmd',
          ),
          'gang_2': GangConfig(gangId: 'gang_2', customName: 'Kettle'),
        },
      );
      await dao.upsertHouseholdDevice('house_1', assignment, updatedAt: 1100);

      const runtime = DeviceRuntime(
        deviceId: 'SV-SKT2-100',
        online: true,
        lastSeen: 1200,
        firmwareVersion: '2.1.0',
        gangs: <String, GangRuntime>{
          'gang_1': GangRuntime(
            gangId: 'gang_1',
            relayCmd: true,
            relayState: true,
            telemetry: GangTelemetry(
              voltage: 221.0,
              current: 1.5,
              powerWatts: 320.0,
              energyKwh: 2.4,
              powerFactor: 0.96,
              frequency: 60.0,
              timestamp: 1200,
            ),
          ),
        },
      );
      await dao.upsertDeviceRuntime(runtime, syncedAt: 1200);

      final views = await dao.getHouseholdDevices('house_1');
      expect(views.length, 1);
      final view = views.single;
      expect(view.displayName, 'Kitchen Socket');
      expect(view.roomId, 'room_kitchen');
      expect(view.isOnline, isTrue);
      expect(view.gangs.length, 2);
      expect(view.gangs[0].displayName, 'Fridge');
      expect(view.gangs[0].legacyRelayPath, 'switches/switch_gang_1/relayCmd');
      expect(view.gangs[0].relayState, isTrue);
      expect(view.gangs[0].telemetry?.powerFactor, 0.96);
      expect(view.gangs[0].telemetry?.frequency, 60.0);

      // Update room name & verify.
      await dao.upsertRoom(
        'house_1',
        const RoomModel(
          roomId: 'room_kitchen',
          name: 'Dining',
          createdAt: 1000,
        ),
        updatedAt: 1300,
      );
      expect((await dao.getRooms('house_1')).single.name, 'Dining');
    },
  );

  test('enforces unique constraints and foreign-key cascades', () async {
    final db = localDb.db!;

    // Unique constraint on devices.device_id
    await db.insert('devices', <String, Object?>{
      'device_id': 'DEV-UNIQ',
      'device_type': 'switch',
      'updated_at': 100,
    });
    expect(
      () => db.insert('devices', <String, Object?>{
        'device_id': 'DEV-UNIQ',
        'device_type': 'switch',
        'updated_at': 101,
      }),
      throwsA(isA<DatabaseException>()),
    );

    // Insert room + household_device + gang + telemetry
    await dao.upsertRoom(
      'house_1',
      const RoomModel(roomId: 'room_1', name: 'Living', createdAt: 100),
      updatedAt: 100,
    );
    await dao.upsertHouseholdDevice(
      'house_1',
      const HouseholdDevice(
        deviceId: 'DEV-UNIQ',
        customName: 'Wall Switch',
        roomId: 'room_1',
        registeredAt: 100,
        gangs: <String, GangConfig>{
          'gang_1': GangConfig(gangId: 'gang_1', customName: 'Light'),
        },
      ),
      updatedAt: 100,
    );
    await dao.upsertDeviceRuntime(
      const DeviceRuntime(
        deviceId: 'DEV-UNIQ',
        online: true,
        gangs: <String, GangRuntime>{
          'gang_1': GangRuntime(
            gangId: 'gang_1',
            relayCmd: true,
            telemetry: GangTelemetry(
              voltage: 220,
              current: 0.5,
              powerWatts: 110,
            ),
          ),
        },
      ),
    );

    // Deleting room sets household_devices.room_id to NULL (ON DELETE SET NULL).
    await dao.deleteRoom('house_1', 'room_1');
    final viewsAfterRoomDelete = await dao.getHouseholdDevices('house_1');
    expect(viewsAfterRoomDelete.single.roomId, isNull);

    // Deleting parent device cascades to household_devices, gangs, and telemetry_cache.
    await db.delete(
      'devices',
      where: 'device_id = ?',
      whereArgs: <Object?>['DEV-UNIQ'],
    );
    expect(await dao.getHouseholdDevices('house_1'), isEmpty);
    expect(await dao.getTelemetryForGang('DEV-UNIQ', 'gang_1'), isNull);
    final gangRows = await db.query(
      'gangs',
      where: 'device_id = ?',
      whereArgs: <Object?>['DEV-UNIQ'],
    );
    expect(gangRows, isEmpty);
  });

  test(
    'persists data across database close and reopen (simulated app restart)',
    () async {
      await dao.upsertRoom(
        'house_restart',
        const RoomModel(roomId: 'room_bed', name: 'Bedroom', createdAt: 500),
        updatedAt: 500,
      );
      await dao.enqueueOrCoalesce(
        SyncQueueItem(
          operationType: SyncOperationType.roomUpsert,
          entityType: 'room',
          entityId: 'room_bed',
          householdId: 'house_restart',
          payload: const <String, dynamic>{'name': 'Bedroom', 'createdAt': 500},
          createdAt: 500,
          updatedAt: 500,
          idempotencyKey: 'room_upsert:house_restart:room_bed',
        ),
      );
      await localDb.close();

      // Reopen the exact same file path.
      final reopened = LocalDatabase(
        databaseFactoryOverride: databaseFactoryFfi,
        databasePathOverride: dbPath,
      );
      expect(await reopened.initialize(), isTrue);
      final reopenedDao = LocalDeviceDao(reopened);

      final rooms = await reopenedDao.getRooms('house_restart');
      expect(rooms.length, 1);
      expect(rooms.single.name, 'Bedroom');

      final queue = await reopenedDao.getEligibleOperations();
      expect(queue.length, 1);
      expect(queue.single.entityId, 'room_bed');

      await reopened.close();
    },
  );

  test('migrates v1 database non-destructively to v2', () async {
    final migPath = p.join(tempDir.path, 'migrate_v1_v2.db');
    final rawV1 = await databaseFactoryFfi.openDatabase(
      migPath,
      options: OpenDatabaseOptions(
        version: 1,
        onConfigure: (db) => db.execute('PRAGMA foreign_keys = ON;'),
        onCreate: (db, version) => LocalDatabase.createSchemaV1(db),
      ),
    );
    await rawV1.insert('rooms', <String, Object?>{
      'room_id': 'room_legacy',
      'household_id': 'house_mig',
      'name': 'Garage',
      'created_at': 100,
      'updated_at': 100,
    });
    await rawV1.close();

    final upgraded = LocalDatabase(
      databaseFactoryOverride: databaseFactoryFfi,
      databasePathOverride: migPath,
    );
    expect(await upgraded.initialize(), isTrue);
    final upgradedDao = LocalDeviceDao(upgraded);

    final rooms = await upgradedDao.getRooms('house_mig');
    expect(rooms.single.name, 'Garage');

    final cols = await upgraded.db!.rawQuery('PRAGMA table_info(rooms);');
    expect(cols.any((c) => c['name'] == 'data_source'), isTrue);

    final devCols = await upgraded.db!.rawQuery('PRAGMA table_info(devices);');
    expect(devCols.any((c) => c['name'] == 'inventory_label'), isTrue);
    final gangCols = await upgraded.db!.rawQuery('PRAGMA table_info(gangs);');
    expect(
      gangCols.any((c) => c['name'] == 'monitoring_serial_number'),
      isTrue,
    );

    // Verify Device Title + per-gang Sensor UID persist through SQLite v4.
    await upgradedDao.upsertPhysicalDevice(
      const PhysicalDevice(
        deviceId: 'SV-SKT2-V4TEST',
        serialNumber: 'SN-V4-01',
        deviceType: ScaleDeviceType.socket,
        hardwareModel: 'ScaleVision 2G Socket',
        hardwareVersion: '1.0',
        inventoryLabel: 'Bedroom Smart Socket',
        gangCount: 2,
        claimStatus: DeviceClaimStatus.claimed,
        ownerHouseId: 'house_mig',
        capabilities: DeviceCapabilities(
          relayControl: false,
          electricityMonitoring: true,
        ),
        gangSpecs: <String, GangSpec>{
          'gang_1': GangSpec(
            gangId: 'gang_1',
            gangNumber: 1,
            hasRelay: false,
            hasMonitoring: true,
            sensorType: GangSensorType.pzem004t,
            monitoringSerialNumber: 'PZEM-V4-001',
          ),
          'gang_2': GangSpec(
            gangId: 'gang_2',
            gangNumber: 2,
            hasRelay: false,
            hasMonitoring: true,
            sensorType: GangSensorType.pzem004t,
            monitoringSerialNumber: 'PZEM-V4-002',
          ),
        },
      ),
    );
    final reloaded = await upgradedDao.getPhysicalDevice('SV-SKT2-V4TEST');
    expect(reloaded?.inventoryLabel, 'Bedroom Smart Socket');
    expect(
      reloaded?.gangSpecs['gang_1']?.monitoringSerialNumber,
      'PZEM-V4-001',
    );
    expect(
      reloaded?.gangSpecs['gang_2']?.monitoringSerialNumber,
      'PZEM-V4-002',
    );

    final hdCols = await upgraded.db!.rawQuery(
      'PRAGMA table_info(household_devices);',
    );
    expect(hdCols.any((c) => c['name'] == 'voice_commands_enabled'), isTrue);

    final tables = await upgraded.db!.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table';",
    );
    final tableNames = tables.map((r) => r['name'].toString()).toSet();
    expect(
      tableNames,
      containsAll(<String>{'voice_command_logs', 'control_logs'}),
    );

    await upgraded.close();
  });
}
