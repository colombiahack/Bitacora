import 'dart:convert';

import 'package:http/http.dart' as http;

/// Índice Kp planetario (actividad geomagnética) del Centro de Predicción del
/// Clima Espacial de NOAA (SWPC). Un Kp alto puede degradar la precisión del
/// GPS del dron.
///
/// Fuente: https://services.swpc.noaa.gov/products/noaa-planetary-k-index-forecast.json
/// Bloques de 3 horas en UTC: medidos ("observed"), estimados ("estimated")
/// y pronosticados ("predicted") para los próximos días.
class KpService {
  const KpService();

  static final Uri _uri = Uri.parse(
      'https://services.swpc.noaa.gov/products/noaa-planetary-k-index-forecast.json');

  /// Igual que [fetch], pero devuelve null si falla: el Kp es un dato
  /// complementario y no debe impedir ver el pronóstico del clima.
  Future<List<KpPoint>?> fetchSafe() async {
    try {
      final points = await fetch();
      return points.isEmpty ? null : points;
    } catch (_) {
      return null;
    }
  }

  Future<List<KpPoint>> fetch() async {
    final res = await http.get(_uri).timeout(const Duration(seconds: 15));
    if (res.statusCode != 200) {
      throw Exception('NOAA respondió ${res.statusCode}');
    }
    return parse(jsonDecode(res.body));
  }

  /// Acepta el formato actual (lista de objetos) y el anterior (lista de
  /// listas con una fila de encabezado), por si NOAA vuelve a cambiarlo.
  static List<KpPoint> parse(Object? json) {
    if (json is! List || json.isEmpty) return const [];
    final out = <KpPoint>[];

    if (json.first is Map) {
      for (final row in json.whereType<Map>()) {
        final p = _point(row['time_tag'], row['kp'] ?? row['Kp'], row['observed']);
        if (p != null) out.add(p);
      }
    } else if (json.first is List) {
      final header = (json.first as List).map((e) => '$e'.toLowerCase()).toList();
      final iTime = header.indexOf('time_tag');
      final iKp = header.indexOf('kp');
      final iKind = header.indexOf('observed');
      if (iTime < 0 || iKp < 0) return const [];
      for (final row in json.skip(1).whereType<List>()) {
        final p = _point(
          iTime < row.length ? row[iTime] : null,
          iKp < row.length ? row[iKp] : null,
          iKind >= 0 && iKind < row.length ? row[iKind] : null,
        );
        if (p != null) out.add(p);
      }
    }
    out.sort((a, b) => a.startUtc.compareTo(b.startUtc));
    return out;
  }

  static KpPoint? _point(Object? time, Object? kp, Object? kind) {
    final t = DateTime.tryParse('${time ?? ''}'.replaceFirst(' ', 'T'));
    final v = kp is num ? kp.toDouble() : double.tryParse('${kp ?? ''}');
    if (t == null || v == null) return null;
    // NOAA publica en UTC sin indicar la zona horaria.
    final utc = DateTime.utc(t.year, t.month, t.day, t.hour, t.minute);
    return KpPoint(startUtc: utc, kp: v, kind: '${kind ?? ''}');
  }

  /// Kp del bloque de 3 horas que contiene [time] (cualquier zona horaria).
  static KpPoint? at(List<KpPoint>? points, DateTime time) {
    if (points == null) return null;
    final t = time.toUtc();
    for (final p in points) {
      if (!t.isBefore(p.startUtc) && t.isBefore(p.startUtc.add(const Duration(hours: 3)))) {
        return p;
      }
    }
    return null;
  }
}

/// Un bloque de 3 horas del índice Kp.
class KpPoint {
  const KpPoint({required this.startUtc, required this.kp, required this.kind});

  final DateTime startUtc;
  final double kp;

  /// "observed", "estimated" o "predicted".
  final String kind;

  String get kindLabel => switch (kind) {
        'observed' => 'medido',
        'estimated' => 'estimado',
        'predicted' => 'pronóstico',
        _ => '',
      };

  /// Nivel de tormenta geomagnética NOAA (G1 = Kp 5 … G5 = Kp 9).
  String get level {
    if (kp >= 5) return 'Tormenta geomagnética G${(kp.floor() - 4).clamp(1, 5)}';
    if (kp >= 4) return 'Actividad alta';
    return 'Tranquilo';
  }

  String get gpsEffect {
    if (kp >= 5) return 'Riesgo de errores o pérdida de GPS';
    if (kp >= 4) return 'Puede bajar la precisión del GPS';
    return 'Sin efecto esperado en el GPS';
  }
}
