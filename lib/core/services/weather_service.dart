import 'dart:convert';

import 'package:http/http.dart' as http;

import '../errors/aero_exception.dart';

class WeatherData {
  const WeatherData({
    required this.summary,
    required this.windKmh,
    required this.tempC,
  });

  final String summary;
  final double windKmh;
  final double tempC;
}

/// Clima actual desde Open-Meteo (gratuito, sin clave). Requiere internet.
class WeatherService {
  const WeatherService();

  Future<WeatherData> fetch(double latitude, double longitude) async {
    final uri = Uri.https('api.open-meteo.com', '/v1/forecast', {
      'latitude': latitude.toStringAsFixed(4),
      'longitude': longitude.toStringAsFixed(4),
      'current': 'temperature_2m,weather_code,wind_speed_10m',
      'wind_speed_unit': 'kmh',
    });
    final res = await http.get(uri).timeout(const Duration(seconds: 12));
    if (res.statusCode != 200) {
      throw AeroException('El servicio del clima respondió con error ${res.statusCode}.');
    }
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    final cur = body['current'] as Map<String, dynamic>?;
    if (cur == null) {
      throw const AeroException('No se recibieron datos del clima.');
    }
    final temp = (cur['temperature_2m'] as num?)?.toDouble() ?? 0;
    final wind = (cur['wind_speed_10m'] as num?)?.toDouble() ?? 0;
    final code = (cur['weather_code'] as num?)?.toInt() ?? 0;
    return WeatherData(
      summary: '${_describe(code)}, ${temp.toStringAsFixed(0)} °C',
      windKmh: wind,
      tempC: temp,
    );
  }

  /// Pronóstico por horas de hoy (hora local del lugar) para planear el día.
  Future<List<HourForecast>> fetchDay(double latitude, double longitude) async {
    final uri = Uri.https('api.open-meteo.com', '/v1/forecast', {
      'latitude': latitude.toStringAsFixed(4),
      'longitude': longitude.toStringAsFixed(4),
      'hourly': 'temperature_2m,weather_code,wind_speed_10m,wind_speed_120m,'
          'wind_gusts_10m,wind_direction_10m,precipitation_probability,'
          'visibility,cloud_cover',
      'wind_speed_unit': 'kmh',
      'timezone': 'auto',
      'forecast_days': '1',
    });
    final res = await http.get(uri).timeout(const Duration(seconds: 15));
    if (res.statusCode != 200) {
      throw AeroException('El servicio del clima respondió con error ${res.statusCode}.');
    }
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    final h = body['hourly'] as Map<String, dynamic>?;
    final times = (h?['time'] as List?)?.cast<String>();
    if (h == null || times == null || times.isEmpty) {
      throw const AeroException('No se recibió el pronóstico.');
    }
    double valueAt(String key, int i) {
      final list = h[key] as List?;
      final v = (list == null || i >= list.length) ? null : list[i];
      return (v as num?)?.toDouble() ?? 0;
    }

    return [
      for (var i = 0; i < times.length; i++)
        HourForecast(
          time: DateTime.parse(times[i]),
          tempC: valueAt('temperature_2m', i),
          weatherCode: valueAt('weather_code', i).toInt(),
          wind10Kmh: valueAt('wind_speed_10m', i),
          wind120Kmh: valueAt('wind_speed_120m', i),
          gustKmh: valueAt('wind_gusts_10m', i),
          windDirDeg: valueAt('wind_direction_10m', i),
          precipProb: valueAt('precipitation_probability', i),
          visibilityM: valueAt('visibility', i),
          cloudCover: valueAt('cloud_cover', i),
        ),
    ];
  }

  static String describe(int code) => _describe(code);

  static String _describe(int code) {
    if (code == 0) return 'Despejado';
    if (code == 1 || code == 2) return 'Parcialmente nublado';
    if (code == 3) return 'Nublado';
    if (code == 45 || code == 48) return 'Niebla';
    if (code >= 51 && code <= 57) return 'Llovizna';
    if (code >= 61 && code <= 67) return 'Lluvia';
    if (code >= 71 && code <= 77) return 'Nieve';
    if (code >= 80 && code <= 82) return 'Chubascos';
    if (code >= 95) return 'Tormenta';
    return 'Variable';
  }
}

/// Una hora del pronóstico de Open-Meteo.
class HourForecast {
  const HourForecast({
    required this.time,
    required this.tempC,
    required this.weatherCode,
    required this.wind10Kmh,
    required this.wind120Kmh,
    required this.gustKmh,
    required this.windDirDeg,
    required this.precipProb,
    required this.visibilityM,
    required this.cloudCover,
  });

  final DateTime time;
  final double tempC;
  final int weatherCode;
  final double wind10Kmh;

  /// Viento a 120 m: la altura máxima de vuelo UAS (122 m).
  final double wind120Kmh;
  final double gustKmh;
  final double windDirDeg;
  final double precipProb;
  final double visibilityM;
  final double cloudCover;

  /// El peor viento que encontrará el dron: el de altura o las ráfagas.
  double get worstWindKmh => wind120Kmh > gustKmh ? wind120Kmh : gustKmh;

  String get summary =>
      '${WeatherService.describe(weatherCode)}, ${tempC.toStringAsFixed(0)} °C';

  /// Dirección de donde sopla el viento, en palabras.
  String get windFrom {
    const names = ['norte', 'noreste', 'este', 'sureste', 'sur', 'suroeste', 'oeste', 'noroeste'];
    return 'Del ${names[((windDirDeg % 360) / 45).round() % 8]}';
  }
}
