class ArimaForecastData {
  const ArimaForecastData({
    required this.forecast30Kwh,
    required this.arimaDescription,
    required this.days,
    required this.generatedAt,
  });

  final double? forecast30Kwh;
  final String? arimaDescription;
  final List<double> days;
  final String? generatedAt;

  factory ArimaForecastData.fromMap(Map<dynamic, dynamic>? map) {
    if (map == null || map.isEmpty) {
      return const ArimaForecastData(
        forecast30Kwh: null,
        arimaDescription: null,
        days: [],
        generatedAt: null,
      );
    }
    final rawDays = map['days'];
    List<double> days = <double>[];
    if (rawDays is List) {
      days = rawDays.map((e) => (e as num).toDouble()).toList();
    }
    final f30 = map['forecast30Kwh'] ?? map['forecast_30_kwh'];
    return ArimaForecastData(
      forecast30Kwh: f30 is num ? f30.toDouble() : double.tryParse('$f30'),
      arimaDescription: map['arimaDescription']?.toString() ?? map['arima_description']?.toString(),
      days: days,
      generatedAt: map['generated_at']?.toString(),
    );
  }
}
