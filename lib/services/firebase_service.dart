import 'package:firebase_database/firebase_database.dart';
import 'package:firebase_core/firebase_core.dart';

import '../constants/billing.dart';
import '../models/arima_forecast_model.dart';
import '../models/household_model.dart';
import '../models/realtime_monitoring_model.dart';

class FirebaseService {
  FirebaseService({required this.firebaseEnabled});

  final bool firebaseEnabled;
  FirebaseDatabase get db => FirebaseDatabase.instance;
  static Map<String, dynamic> _templateRealtimeMonitoring() => <String, dynamic>{
        'voltage': 0,
        'todayKwh': 0,
        'todayCostPhp': 0,
        'monthKwh': 0,
        'monthCostPhp': 0,
        'slots': <String, dynamic>{
          'slot1': <String, dynamic>{
            'name': 'Slot 1',
            'current': 0,
            'power_watts': 0,
            'status': 'Idle',
          },
          'slot2': <String, dynamic>{
            'name': 'Slot 2',
            'current': 0,
            'power_watts': 0,
            'status': 'Idle',
          },
          'slot3': <String, dynamic>{
            'name': 'Slot 3',
            'current': 0,
            'power_watts': 0,
            'status': 'Idle',
          },
        },
      };

  final Map<String, dynamic> _demoRealtimeMonitoring = <String, dynamic>{
    'voltage': 220.5,
    'todayKwh': 4.2,
    'todayCostPhp': 4.2 * kElectricityRatePhpPerKwh,
    'monthKwh': 112.6,
    'monthCostPhp': 112.6 * kElectricityRatePhpPerKwh,
    'slots': <String, dynamic>{
      'slot1': <String, dynamic>{
        'name': 'Refrigerator',
        'current': 1.42,
        'power_watts': 313.1,
        'status': 'Running',
      },
      'slot2': <String, dynamic>{
        'name': 'Air Conditioner',
        'current': 4.80,
        'power_watts': 1056.0,
        'status': 'Running',
      },
      'slot3': <String, dynamic>{
        'name': 'TV + Devices',
        'current': 2.30,
        'power_watts': 506.0,
        'status': 'Running',
      },
    },
  };

  final Map<String, dynamic> _demoNodes = <String, dynamic>{
    'outlet_node_1': {
      'type': 'outlet',
      'label': 'Living Room Outlet',
      'slot1': {'label': 'Refrigerator', 'watts': 145.2, 'vrms': 219.8, 'irms': 0.66, 'kwh': 1.42, 'timestamp': 1746180000000},
      'slot2': {'label': 'TV', 'watts': 90.1, 'vrms': 219.8, 'irms': 0.41, 'kwh': 0.74, 'timestamp': 1746180000000},
    },
    'switch_node_1': {
      'type': 'switch',
      'label': 'Living Room Bulb',
      'watts': 60.0,
      'kwh': 0.21,
      'relay': true,
      'relay_cmd': true,
    },
  };

  String _safeHouseId(String houseId) {
    final safe = houseId.replaceAll(RegExp(r'[.#$\[\]]'), '_');
    return safe.isEmpty ? 'house_demo' : safe;
  }

  Stream<RealtimeMonitoring> realtimeMonitoringStream(String houseId) {
    if (!firebaseEnabled) {
      return Stream<RealtimeMonitoring>.periodic(
        const Duration(seconds: 2),
        (_) => RealtimeMonitoring.fromMap(_demoRealtimeMonitoring),
      ).startWith(RealtimeMonitoring.fromMap(_demoRealtimeMonitoring));
    }
    final safeHouseId = _safeHouseId(houseId);
    // ESP32 firmware writes a flat JSON document under `sensor_data` (see Arduino sendToFirebase).
    final ref = db.ref('households/$safeHouseId/sensor_data');
    return ref.onValue.map((event) {
      final raw = event.snapshot.value as Map?;
      return RealtimeMonitoring.fromMap(raw?.cast<dynamic, dynamic>());
    }).handleError((_) => const RealtimeMonitoring(
          voltage: 0,
          slots: [],
          todayKwh: null,
          todayCostPhp: null,
          monthKwh: null,
          monthCostPhp: null,
        ));
  }

  Stream<ArimaForecastData> arimaForecastStream(String houseId) {
    if (!firebaseEnabled) {
      final demo = ArimaForecastData(
        forecast30Kwh: 112.6,
        arimaDescription: 'The model looks back at recent daily totals to project the next week.',
        days: const <double>[3.8, 4.0, 3.9, 4.1, 4.2, 4.0, 4.3],
        generatedAt: DateTime.now().toIso8601String(),
      );
      return Stream<ArimaForecastData>.value(demo);
    }
    final safeHouseId = _safeHouseId(houseId);
    return db.ref('households/$safeHouseId/arima_forecast').onValue.map((event) {
      final raw = event.snapshot.value as Map?;
      return ArimaForecastData.fromMap(raw?.cast<dynamic, dynamic>());
    }).handleError((_) => const ArimaForecastData(
          forecast30Kwh: null,
          arimaDescription: null,
          days: [],
          generatedAt: null,
        ));
  }

  Stream<Map<String, dynamic>> nodesStream(String houseId) {
    if (!firebaseEnabled) {
      return Stream<Map<String, dynamic>>.periodic(
        const Duration(seconds: 2),
        (_) => Map<String, dynamic>.from(_demoNodes),
      ).startWith(Map<String, dynamic>.from(_demoNodes));
    }
    final safeHouseId = _safeHouseId(houseId);
    final ref = db.ref('households/$safeHouseId/nodes');
    return ref.onValue.map((event) {
      final raw = event.snapshot.value as Map?;
      return raw?.cast<String, dynamic>() ?? <String, dynamic>{};
    }).handleError((_) => <String, dynamic>{});
  }

  Future<void> ensureHouseholdProfile({
    required String houseId,
    required String email,
    String? nickname,
  }) async {
    if (!firebaseEnabled) return;
    final safeHouseId = _safeHouseId(houseId);
    final ref = db.ref('households/$safeHouseId');
    try {
      final snap = await ref.get();
      if (!snap.exists) {
        final cleanNickname = (nickname ?? '').trim();
        final displayName =
            cleanNickname.isNotEmpty ? cleanNickname : email.split('@').first;
        await ref.set({
          'name': displayName,
          'nickname': cleanNickname.isNotEmpty ? cleanNickname : null,
          'email': email,
          'created_at': DateTime.now().toIso8601String(),
          'nodes': {},
          'daily_totals': {},
          'realtime_monitoring': _templateRealtimeMonitoring(),
          'arima_forecast': {
            'forecast30Kwh': 0,
            'arimaDescription': '',
            'generated_at': '',
            'days': <double>[],
          },
        });
      } else {
        await ref.child('email').set(email);
        if (nickname != null && nickname.trim().isNotEmpty) {
          await ref.child('name').set(nickname.trim());
          await ref.child('nickname').set(nickname.trim());
        }
        final monSnap = await ref.child('realtime_monitoring').get();
        if (!monSnap.exists) {
          await ref.child('realtime_monitoring').set(_templateRealtimeMonitoring());
        }
        final arimaSnap = await ref.child('arima_forecast').get();
        if (!arimaSnap.exists) {
          await ref.child('arima_forecast').set({
            'forecast30Kwh': 0,
            'arimaDescription': '',
            'generated_at': '',
            'days': <double>[],
          });
        }
      }
    } on FirebaseException catch (e) {
      throw Exception('db-write-failed:${e.code}:${e.message ?? ''}');
    } catch (e) {
      throw Exception('db-write-failed:unknown:$e');
    }
  }

  Future<void> toggleRelay(String houseId, String nodeId, bool state) async {
    if (!firebaseEnabled) {
      final node = _demoNodes[nodeId];
      if (node is Map<String, dynamic>) {
        node['relay_cmd'] = state;
        node['relay'] = state;
      }
      return;
    }
    final safeHouseId = _safeHouseId(houseId);
    try {
      await db.ref('households/$safeHouseId/nodes/$nodeId/relay_cmd').set(state);
    } catch (_) {
      // Avoid crashing UI if RTDB path/rules are not ready.
    }
  }

  Future<List<double>> getLast30DailyKwh(String houseId) async {
    if (!firebaseEnabled) {
      return <double>[
        3.8, 4.0, 3.9, 4.1, 4.2, 4.0, 4.3, 4.1, 4.4, 4.0,
        4.2, 4.5, 4.4, 4.1, 4.0, 4.3, 4.6, 4.2, 4.1, 4.0,
        4.3, 4.5, 4.2, 4.4, 4.7, 4.3, 4.2, 4.1, 4.5, 4.3,
      ];
    }
    final safeHouseId = _safeHouseId(houseId);
    try {
      final snap = await db
          .ref('households/$safeHouseId/daily_totals')
          .orderByKey()
          .limitToLast(30)
          .get();
      if (!snap.exists || snap.value is! Map) return <double>[];
      final rows = (snap.value as Map).entries.toList()
        ..sort((a, b) => a.key.toString().compareTo(b.key.toString()));
      return rows.map((e) {
        final m =
            (e.value as Map?)?.cast<dynamic, dynamic>() ?? <dynamic, dynamic>{};
        return ((m['kwh'] ?? 0) as num).toDouble();
      }).toList();
    } catch (_) {
      return <double>[];
    }
  }

  Future<void> saveForecast(String houseId, List<double> days) async {
    if (!firebaseEnabled) return;
    final safeHouseId = _safeHouseId(houseId);
    final ref = db.ref('households/$safeHouseId/arima_forecast');
    try {
      final snap = await ref.get();
      final Map<String, dynamic> merged = <String, dynamic>{};
      if (snap.value is Map) {
        final raw = (snap.value as Map).cast<dynamic, dynamic>();
        for (final e in raw.entries) {
          merged[e.key.toString()] = e.value;
        }
      }
      merged['generated_at'] = DateTime.now().toIso8601String();
      merged['days'] = days;
      await ref.set(merged);
    } catch (_) {}
  }

  Stream<List<AlertModel>> alertsStream(String houseId) {
    if (!firebaseEnabled) {
      return Stream.value(<AlertModel>[
        const AlertModel(title: 'Demo warning', message: 'AC usage exceeded threshold', severity: 'warning', timestamp: 1746180000000),
        const AlertModel(title: 'Demo info', message: 'Forecast updated successfully', severity: 'info', timestamp: 1746170000000),
      ]);
    }
    final safeHouseId = _safeHouseId(houseId);
    return db.ref('households/$safeHouseId/alerts').onValue.map((event) {
      final raw = event.snapshot.value as Map?;
      if (raw == null) return <AlertModel>[];
      final list = raw.values
          .map((e) => AlertModel.fromMap((e as Map).cast<dynamic, dynamic>()))
          .toList();
      list.sort((a, b) => b.timestamp.compareTo(a.timestamp));
      return list;
    }).handleError((_) => <AlertModel>[]);
  }
}

extension<T> on Stream<T> {
  Stream<T> startWith(T value) async* {
    yield value;
    yield* this;
  }
}
