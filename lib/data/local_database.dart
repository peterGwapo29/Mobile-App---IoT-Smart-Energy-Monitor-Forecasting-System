import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

/// Manages the local SQLite database (`scalevision_local.db`) with foreign keys,
/// schema versioning, and non-destructive migrations.
class LocalDatabase {
  LocalDatabase({
    DatabaseFactory? databaseFactoryOverride,
    String? databasePathOverride,
  }) : _databaseFactoryOverride = databaseFactoryOverride,
       _databasePathOverride = databasePathOverride;

  static const String databaseFileName = 'scalevision_local.db';
  static const int kSchemaVersion = 5;

  final DatabaseFactory? _databaseFactoryOverride;
  final String? _databasePathOverride;

  Database? _db;
  bool _isAvailable = false;
  String? _initError;

  Database? get db => _db;
  bool get isAvailable => _isAvailable && _db != null && _db!.isOpen;
  String? get initError => _initError;

  /// Opens and initializes the SQLite database safely.
  ///
  /// Initialization failures are captured in [initError] with [isAvailable]
  /// set to `false` so startup and demo mode never crash.
  Future<bool> initialize() async {
    if (isAvailable) return true;
    try {
      final factory = _databaseFactoryOverride ?? databaseFactory;
      final dbPath =
          _databasePathOverride ??
          p.join(await factory.getDatabasesPath(), databaseFileName);

      _db = await factory.openDatabase(
        dbPath,
        options: OpenDatabaseOptions(
          version: kSchemaVersion,
          onConfigure: (db) async {
            await db.execute('PRAGMA foreign_keys = ON;');
          },
          onCreate: (db, version) async {
            await createSchemaV1(db);
            if (version >= 2) {
              await _migrateV1ToV2(db);
            }
            if (version >= 3) {
              await _migrateV2ToV3(db);
            }
            if (version >= 4) {
              await _migrateV3ToV4(db);
            }
            if (version >= 5) {
              await _migrateV4ToV5(db);
            }
          },
          onUpgrade: (db, oldVersion, newVersion) async {
            if (oldVersion < 2 && newVersion >= 2) {
              await _migrateV1ToV2(db);
            }
            if (oldVersion < 3 && newVersion >= 3) {
              await _migrateV2ToV3(db);
            }
            if (oldVersion < 4 && newVersion >= 4) {
              await _migrateV3ToV4(db);
            }
            if (oldVersion < 5 && newVersion >= 5) {
              await _migrateV4ToV5(db);
            }
          },
        ),
      );
      _isAvailable = true;
      _initError = null;
      return true;
    } catch (e) {
      _isAvailable = false;
      _initError = e.toString();
      debugPrint('LocalDatabase initialization failed: $e');
      return false;
    }
  }

  /// Creates the initial v1 schema. Exposed for deterministic migration tests.
  @visibleForTesting
  static Future<void> createSchemaV1(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS devices (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        device_id TEXT NOT NULL UNIQUE,
        serial_number TEXT NOT NULL DEFAULT '',
        device_type TEXT NOT NULL,
        model TEXT NOT NULL DEFAULT '',
        hardware_version TEXT NOT NULL DEFAULT '',
        gang_count INTEGER NOT NULL DEFAULT 0,
        claim_status TEXT NOT NULL DEFAULT 'unknown',
        owner_house_id TEXT,
        claimed_at INTEGER,
        firmware_version TEXT,
        online_status INTEGER NOT NULL DEFAULT 0,
        last_seen INTEGER NOT NULL DEFAULT 0,
        capabilities_json TEXT NOT NULL DEFAULT '{}',
        created_at INTEGER NOT NULL DEFAULT 0,
        updated_at INTEGER NOT NULL,
        synced_at INTEGER
      );
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS rooms (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        room_id TEXT NOT NULL,
        household_id TEXT NOT NULL,
        name TEXT NOT NULL,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL,
        synced_at INTEGER,
        UNIQUE(household_id, room_id)
      );
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS household_devices (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        device_id TEXT NOT NULL,
        household_id TEXT NOT NULL,
        display_name TEXT NOT NULL,
        room_id TEXT,
        linked_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL,
        synced_at INTEGER,
        UNIQUE(household_id, device_id),
        FOREIGN KEY (device_id) REFERENCES devices(device_id) ON DELETE CASCADE,
        FOREIGN KEY (household_id, room_id) REFERENCES rooms(household_id, room_id) ON DELETE NO ACTION
      );
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS gangs (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        gang_id TEXT NOT NULL,
        device_id TEXT NOT NULL,
        gang_index INTEGER NOT NULL,
        label TEXT NOT NULL,
        room_label TEXT,
        appliance_type TEXT,
        sensor_type TEXT NOT NULL DEFAULT 'none',
        sensor_channel TEXT,
        has_relay INTEGER NOT NULL DEFAULT 0,
        has_monitoring INTEGER NOT NULL DEFAULT 0,
        has_voltage INTEGER NOT NULL DEFAULT 0,
        has_current INTEGER NOT NULL DEFAULT 0,
        has_power INTEGER NOT NULL DEFAULT 0,
        has_energy INTEGER NOT NULL DEFAULT 0,
        has_power_factor INTEGER NOT NULL DEFAULT 0,
        has_frequency INTEGER NOT NULL DEFAULT 0,
        legacy_relay_path TEXT,
        relay_cmd INTEGER NOT NULL DEFAULT 0,
        relay_state INTEGER,
        alert_threshold_watts REAL,
        is_hidden INTEGER NOT NULL DEFAULT 0,
        sort_order INTEGER,
        updated_at INTEGER NOT NULL,
        synced_at INTEGER,
        UNIQUE(device_id, gang_id),
        FOREIGN KEY (device_id) REFERENCES devices(device_id) ON DELETE CASCADE
      );
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS telemetry_cache (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        device_id TEXT NOT NULL,
        gang_id TEXT NOT NULL,
        voltage REAL NOT NULL DEFAULT 0,
        current REAL NOT NULL DEFAULT 0,
        active_power REAL NOT NULL DEFAULT 0,
        energy_kwh REAL NOT NULL DEFAULT 0,
        power_factor REAL,
        frequency REAL,
        recorded_at INTEGER NOT NULL,
        synced_at INTEGER,
        UNIQUE(device_id, gang_id),
        FOREIGN KEY (device_id, gang_id) REFERENCES gangs(device_id, gang_id) ON DELETE CASCADE
      );
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS sync_queue (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        operation_type TEXT NOT NULL,
        entity_type TEXT NOT NULL,
        entity_id TEXT NOT NULL,
        household_id TEXT NOT NULL,
        payload TEXT NOT NULL,
        status TEXT NOT NULL DEFAULT 'pending',
        retry_count INTEGER NOT NULL DEFAULT 0,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL,
        last_error TEXT,
        idempotency_key TEXT NOT NULL UNIQUE
      );
    ''');

    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_rooms_household ON rooms(household_id);',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_household_devices_household ON household_devices(household_id);',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_gangs_device ON gangs(device_id);',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_sync_queue_status_created ON sync_queue(status, created_at);',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_sync_queue_entity ON sync_queue(household_id, entity_type, entity_id);',
    );
  }

  /// Non-destructive migration from v1 to v2 adding provenance tracking.
  static Future<void> _migrateV1ToV2(Database db) async {
    final roomCols = await db.rawQuery('PRAGMA table_info(rooms);');
    final hasRoomSource = roomCols.any((c) => c['name'] == 'data_source');
    if (!hasRoomSource) {
      await db.execute(
        "ALTER TABLE rooms ADD COLUMN data_source TEXT NOT NULL DEFAULT 'local_cache';",
      );
    }

    final hdCols = await db.rawQuery('PRAGMA table_info(household_devices);');
    final hasHdSource = hdCols.any((c) => c['name'] == 'data_source');
    if (!hasHdSource) {
      await db.execute(
        "ALTER TABLE household_devices ADD COLUMN data_source TEXT NOT NULL DEFAULT 'local_cache';",
      );
    }
  }

  /// Non-destructive migration from v2 to v3 adding offline pending
  /// registration intents (storing hashed claim credentials only).
  static Future<void> _migrateV2ToV3(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS pending_registrations (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        household_id TEXT NOT NULL,
        device_id TEXT NOT NULL,
        claim_token_hash TEXT NOT NULL,
        type_hint TEXT NOT NULL DEFAULT 'unknown',
        status TEXT NOT NULL DEFAULT 'pending_verification',
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL,
        last_error TEXT,
        UNIQUE(household_id, device_id)
      );
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_pending_reg_household ON pending_registrations(household_id, status);',
    );
  }

  /// Non-destructive migration from v3 to v4 adding device title and
  /// per-gang monitoring sensor UID persistence.
  static Future<void> _migrateV3ToV4(Database db) async {
    final devCols = await db.rawQuery('PRAGMA table_info(devices);');
    if (!devCols.any((c) => c['name'] == 'inventory_label')) {
      await db.execute('ALTER TABLE devices ADD COLUMN inventory_label TEXT;');
    }

    final gangCols = await db.rawQuery('PRAGMA table_info(gangs);');
    if (!gangCols.any((c) => c['name'] == 'monitoring_serial_number')) {
      await db.execute(
        'ALTER TABLE gangs ADD COLUMN monitoring_serial_number TEXT;',
      );
    }
  }

  /// Non-destructive migration from v4 to v5 adding voice command setting
  /// persistence and `voice_command_logs` / `control_logs` tables.
  static Future<void> _migrateV4ToV5(Database db) async {
    final hdCols = await db.rawQuery('PRAGMA table_info(household_devices);');
    if (!hdCols.any((c) => c['name'] == 'voice_commands_enabled')) {
      await db.execute(
        'ALTER TABLE household_devices ADD COLUMN voice_commands_enabled INTEGER NOT NULL DEFAULT 0;',
      );
    }

    await db.execute('''
      CREATE TABLE IF NOT EXISTS voice_command_logs (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        user_id TEXT NOT NULL,
        device_id TEXT NOT NULL,
        recognized_text TEXT NOT NULL,
        interpreted_action TEXT,
        processing_status TEXT NOT NULL,
        created_at INTEGER NOT NULL
      );
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_voice_logs_user_created ON voice_command_logs(user_id, created_at DESC);',
    );

    await db.execute('''
      CREATE TABLE IF NOT EXISTS control_logs (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        device_id TEXT NOT NULL,
        outlet_gang_id TEXT NOT NULL,
        user_id TEXT NOT NULL,
        voice_command_id INTEGER,
        command TEXT NOT NULL,
        command_source TEXT NOT NULL,
        execution_status TEXT NOT NULL,
        executed_at INTEGER NOT NULL,
        FOREIGN KEY (voice_command_id) REFERENCES voice_command_logs(id) ON DELETE SET NULL
      );
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_control_logs_device_executed ON control_logs(device_id, executed_at DESC);',
    );
  }

  Future<void> close() async {
    final database = _db;
    _db = null;
    _isAvailable = false;
    if (database != null && database.isOpen) {
      await database.close();
    }
  }
}
