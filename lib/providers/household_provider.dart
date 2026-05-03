import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../constants/billing.dart';
import '../models/arima_forecast_model.dart';
import '../models/household_model.dart';
import '../models/node_model.dart';
import '../models/realtime_monitoring_model.dart';
import '../services/auth_service.dart';
import '../services/arima_service.dart';
import '../services/firebase_service.dart';

class HouseholdProvider extends ChangeNotifier {
  HouseholdProvider({
    required AuthService authService,
    required FirebaseService firebaseService,
  })  : _authService = authService,
        _firebaseService = firebaseService;

  final AuthService _authService;
  final FirebaseService _firebaseService;
  final ArimaService _arima = ArimaService();
  static const String _forecastLastRunPrefix = 'scalevision_forecast_last_run_';

  StreamSubscription<Map<String, dynamic>>? _nodesSub;
  StreamSubscription<RealtimeMonitoring>? _monitoringSub;
  StreamSubscription<ArimaForecastData>? _arimaSub;
  List<NodeModel> _nodes = <NodeModel>[];
  List<double> _forecast = <double>[];
  RealtimeMonitoring _monitoring = RealtimeMonitoring.fromMap(null);
  ArimaForecastData _arimaFromDb = const ArimaForecastData(
    forecast30Kwh: null,
    arimaDescription: null,
    days: [],
    generatedAt: null,
  );

  List<NodeModel> get nodes => _nodes;
  List<double> get forecast => _forecast;
  RealtimeMonitoring get realtimeMonitoring => _monitoring;
  ArimaForecastData get arimaFromDb => _arimaFromDb;
  String get houseId => _authService.houseId;
  /// Legacy per-node cumulative kWh (older `nodes/` layout).
  double get totalKwh => _nodes.fold(0, (a, b) => a + b.totalKwh);
  double get totalCostPhp => totalKwh * kElectricityRatePhpPerKwh;

  /// Energy today from `realtime_monitoring/todayKwh` (ESP or Cloud Function), else legacy [totalKwh].
  double get todayKwhDisplay => _monitoring.todayKwh ?? totalKwh;

  /// Cost today from RTDB or derived from [todayKwhDisplay].
  double get todayCostDisplay =>
      _monitoring.todayCostPhp ?? (todayKwhDisplay * kElectricityRatePhpPerKwh);

  bool get hasRealtimeLayout =>
      _monitoring.slots.isNotEmpty || _monitoring.voltage > 0 || _monitoring.todayKwh != null;

  List<NodeModel> get outletNodes => _nodes.where((e) => e.isOutlet).toList();
  List<NodeModel> get switchNodes => _nodes.where((e) => e.isSwitch).toList();

  void attach() {
    final id = houseId;
    if (id.isEmpty) return;
    _nodesSub?.cancel();
    _monitoringSub?.cancel();
    _arimaSub?.cancel();
    _nodesSub = _firebaseService.nodesStream(id).listen(
      (raw) {
        _nodes = raw.entries
            .where((e) => e.value is Map)
            .map((e) => NodeModel.fromMap(e.key, (e.value as Map).cast<dynamic, dynamic>()))
            .toList();
        notifyListeners();
      },
      onError: (error, stackTrace) {
        // Keep app usable even when RTDB path/rules are not ready.
        _nodes = <NodeModel>[];
        notifyListeners();
      },
    );
    _monitoringSub = _firebaseService.realtimeMonitoringStream(id).listen(
      (m) {
        _monitoring = m;
        notifyListeners();
      },
      onError: (_, _) {
        _monitoring = RealtimeMonitoring.fromMap(null);
        notifyListeners();
      },
    );
    _arimaSub = _firebaseService.arimaForecastStream(id).listen(
      (d) {
        _arimaFromDb = d;
        if (d.days.isNotEmpty) {
          _forecast = List<double>.generate(7, (i) {
            if (i < d.days.length) return d.days[i];
            return d.days.last;
          });
        }
        notifyListeners();
      },
      onError: (_, _) {
        _arimaFromDb = const ArimaForecastData(
          forecast30Kwh: null,
          arimaDescription: null,
          days: [],
          generatedAt: null,
        );
        notifyListeners();
      },
    );
    unawaited(triggerDailyForecastIfNeeded());
  }

  Future<void> toggleRelay(String nodeId, bool state) async {
    if (houseId.isEmpty) return;
    try {
      await _firebaseService.toggleRelay(houseId, nodeId, state);
    } catch (_) {
      // Ignore transient DB errors to avoid crashing UI.
    }
  }

  Future<void> runForecastAndSave() async {
    if (houseId.isEmpty) return;
    try {
      final history = await _firebaseService.getLast30DailyKwh(houseId);
      if (history.isEmpty) return;
      _forecast = _arima.forecast(history, 7);
      await _firebaseService.saveForecast(houseId, _forecast);
      notifyListeners();
    } catch (_) {
      // Forecast should never block app navigation.
    }
  }

  Future<void> triggerDailyForecastIfNeeded() async {
    if (houseId.isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    final today = DateTime.now().toIso8601String().substring(0, 10);
    final key = '$_forecastLastRunPrefix$houseId';
    final lastRun = prefs.getString(key);
    if (lastRun == today) return;
    try {
      await runForecastAndSave();
      await prefs.setString(key, today);
    } catch (_) {
      // Keep app responsive even if forecast fails.
    }
  }

  Stream<List<AlertModel>> alertsStream() {
    if (houseId.isEmpty) return Stream.value(<AlertModel>[]);
    return _firebaseService.alertsStream(houseId);
  }

  @override
  void dispose() {
    _nodesSub?.cancel();
    _monitoringSub?.cancel();
    _arimaSub?.cancel();
    super.dispose();
  }
}
