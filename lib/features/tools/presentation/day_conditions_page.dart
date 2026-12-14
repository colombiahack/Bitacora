import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/errors/aero_exception.dart';
import '../../../core/providers.dart';
import '../../../core/services/kp_service.dart';
import '../../../core/services/location_service.dart';
import '../../../core/services/weather_service.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/ui_helpers.dart';
import '../../hangar/domain/aircraft.dart';

/// "Condiciones del día": pronóstico por horas en la ubicación GPS, semáforo
/// de vuelo según el viento máximo de la aeronave, mejor ventana para volar y
/// notas del día. Puede pasar el clima al formulario de registro de vuelo.
class DayConditionsPage extends ConsumerStatefulWidget {
  const DayConditionsPage({super.key});

  @override
  ConsumerState<DayConditionsPage> createState() => _DayConditionsPageState();
}

/// Límite usado cuando la aeronave no tiene viento máximo configurado.
const double _defaultWindLimitKmh = 30;

enum _Go {
  ok('Apto para volar', Color(0xFF1E8E3E), Color(0xFFE3F3E7), Color(0xFF14632B), Icons.check),
  caution('Vuela con precaución', Color(0xFFE8A317), Color(0xFFFDF1D8), Color(0xFF7A4E00),
      Icons.priority_high),
  no('No recomendado volar', Color(0xFFC5221F), Color(0xFFFBE3E2), Color(0xFF8C1512),
      Icons.close);

  const _Go(this.label, this.color, this.background, this.text, this.icon);
  final String label;
  final Color color;
  final Color background;
  final Color text;
  final IconData icon;
}

class _DayConditionsPageState extends ConsumerState<DayConditionsPage> {
  final _notesCtrl = TextEditingController();
  final String _today = kYmd.format(DateTime.now());

  List<HourForecast>? _hours;
  List<KpPoint>? _kp; // null si NOAA no respondió
  DateTime? _updatedAt;
  String? _error;
  bool _loading = false;
  String? _aircraftId;

  @override
  void initState() {
    super.initState();
    _loadNotes();
    // Después del primer frame: setState no se puede llamar dentro de initState.
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void dispose() {
    _notesCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadNotes() async {
    final notes = await ref.read(repositoryProvider).getDayNote(_today);
    if (mounted && _notesCtrl.text.isEmpty) _notesCtrl.text = notes;
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      // El Kp no depende de la ubicación: se pide en paralelo y, si falla,
      // la pantalla sigue funcionando sin él.
      final kpFuture = const KpService().fetchSafe();
      final pos = await const LocationService().getCurrentCoordinates();
      final hours = await const WeatherService().fetchDay(pos.latitude, pos.longitude);
      final kp = await kpFuture;
      if (!mounted) return;
      setState(() {
        _hours = hours;
        _kp = kp;
        _updatedAt = DateTime.now();
      });
    } on AeroException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'No se pudo obtener el pronóstico. Revisa tu conexión a internet.');
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _saveNotes({bool quiet = false}) async {
    await ref.read(repositoryProvider).saveDayNote(_today, _notesCtrl.text.trim());
    if (!quiet && mounted) showSnack(context, 'Notas del día guardadas');
  }

  Future<void> _useInFlight(HourForecast now) async {
    await _saveNotes(quiet: true);
    ref.read(flightPrefillProvider.notifier).state =
        (weatherSummary: now.summary, windKmh: now.wind10Kmh);
    ref.read(tabIndexProvider.notifier).state = 1; // pestaña "Registro"
    if (mounted) Navigator.of(context).popUntil((r) => r.isFirst);
  }

  // ------------------------------------------------------------- Semáforo

  _Go _status(HourForecast h, double limit) {
    final wind = h.worstWindKmh;
    final storm = h.weatherCode >= 95;
    final rain = (h.weatherCode >= 51 && h.weatherCode <= 67) ||
        (h.weatherCode >= 80 && h.weatherCode <= 82);
    final kp = KpService.at(_kp, h.time)?.kp ?? 0;
    if (storm || wind > limit || h.precipProb >= 70 || kp >= 5) return _Go.no;
    if (wind > limit * 0.8 ||
        h.precipProb >= 40 ||
        rain ||
        h.visibilityM < 3000 ||
        kp >= 4) {
      return _Go.caution;
    }
    return _Go.ok;
  }

  String _reason(HourForecast h, double limit, String aircraftName) {
    if (h.weatherCode >= 95) return 'Tormenta en la zona.';
    final parts = <String>[
      'Viento a 120 m ${h.wind120Kmh.toStringAsFixed(0)} km/h y ráfagas de '
          '${h.gustKmh.toStringAsFixed(0)} km/h; límite de $aircraftName: '
          '${limit.toStringAsFixed(0)} km/h.',
      if (h.precipProb >= 40) 'Probabilidad de lluvia ${h.precipProb.toStringAsFixed(0)} %.',
      if (h.visibilityM < 3000)
        'Visibilidad reducida (${(h.visibilityM / 1000).toStringAsFixed(1)} km).',
      if ((KpService.at(_kp, h.time)?.kp ?? 0) >= 4)
        'Índice Kp ${KpService.at(_kp, h.time)!.kp.toStringAsFixed(1)}: '
            '${KpService.at(_kp, h.time)!.gpsEffect.toLowerCase()}.',
    ];
    return parts.join(' ');
  }

  /// Franja apta más larga desde ahora, con luz de día (6:00 a 18:00).
  String _bestWindow(List<HourForecast> upcoming, double limit) {
    int? bestStart;
    var bestLen = 0;
    int? runStart;
    var runLen = 0;
    for (var i = 0; i < upcoming.length; i++) {
      final h = upcoming[i];
      final daylight = h.time.hour >= 6 && h.time.hour < 18;
      if (daylight && _status(h, limit) == _Go.ok) {
        runStart ??= i;
        runLen++;
        if (runLen > bestLen) {
          bestLen = runLen;
          bestStart = runStart;
        }
      } else {
        runStart = null;
        runLen = 0;
      }
    }
    if (bestStart == null) return 'Hoy no hay una franja apta con luz de día';
    final from = upcoming[bestStart].time;
    final to = upcoming[bestStart + bestLen - 1].time.add(const Duration(hours: 1));
    return '${kTimeFmt.format(from)} – ${kTimeFmt.format(to)}';
  }

  // ---------------------------------------------------------------- Build

  @override
  Widget build(BuildContext context) {
    final aircraftList = (ref.watch(aircraftListProvider).valueOrNull ?? const <Aircraft>[])
        .where((a) => a.isUas && a.isActive)
        .toList();
    final aircraft = aircraftList.where((a) => a.id == _aircraftId).firstOrNull ??
        aircraftList.firstOrNull;
    final hasLimit = (aircraft?.maxWindKmh ?? 0) > 0;
    final limit = hasLimit ? aircraft!.maxWindKmh : _defaultWindLimitKmh;
    final aircraftName = aircraft?.name ?? 'tu dron';

    return Scaffold(
      appBar: AppBar(
        title: const Text('Condiciones del día'),
        actions: [
          IconButton(
            tooltip: 'Actualizar pronóstico',
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh),
          ),
        ],
        bottom: _loading
            ? const PreferredSize(
                preferredSize: Size.fromHeight(3),
                child: LinearProgressIndicator(),
              )
            : null,
      ),
      body: SafeArea(
        top: false,
        child: RefreshIndicator(
          onRefresh: _load,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            children: [
              _locationRow(context),
              if (aircraftList.length > 1) ...[
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  value: aircraft?.id,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Aeronave'),
                  items: [
                    for (final a in aircraftList)
                      DropdownMenuItem(value: a.id, child: Text(a.displayName)),
                  ],
                  onChanged: (v) => setState(() => _aircraftId = v),
                ),
              ],
              const SizedBox(height: 16),
              ..._forecastSection(context, limit, aircraftName, hasLimit),
              const SizedBox(height: 16),
              _title(context, 'Notas del día'),
              Text(
                'Lo que el pronóstico no dice: brisa local, neblina, actividad en la zona…',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _notesCtrl,
                minLines: 3,
                maxLines: 6,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(
                  hintText: 'Ej.: brisa fuerte en el cerro después de las 2 p. m.',
                ),
              ),
              const SizedBox(height: 16),
              if (_currentHour() != null)
                FilledButton.icon(
                  onPressed: () => _useInFlight(_currentHour()!),
                  icon: const Icon(Icons.flight_takeoff),
                  label: const Text('Usar en el registro de vuelo'),
                  style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                ),
              const SizedBox(height: 8),
              OutlinedButton(
                onPressed: _saveNotes,
                style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                child: const Text('Guardar notas'),
              ),
              const SizedBox(height: 16),
              Text(
                'Pronóstico de Open-Meteo, calculado por un modelo. Índice Kp de '
                'NOAA (SWPC). No reemplaza la información oficial (METAR).',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Hora actual dentro del pronóstico (o la primera disponible).
  HourForecast? _currentHour() {
    final hours = _hours;
    if (hours == null || hours.isEmpty) return null;
    final now = DateTime.now();
    for (final h in hours) {
      if (h.time.year == now.year &&
          h.time.month == now.month &&
          h.time.day == now.day &&
          h.time.hour == now.hour) {
        return h;
      }
    }
    return hours.first;
  }

  Widget _locationRow(BuildContext context) {
    final style = Theme.of(context).textTheme.bodySmall;
    return Row(
      children: [
        Icon(Icons.place_outlined, size: 18, color: Theme.of(context).colorScheme.primary),
        const SizedBox(width: 6),
        Expanded(
          child: Text('Tu ubicación (GPS) · Hoy, ${kDateFmt.format(DateTime.now())}', style: style),
        ),
        if (_updatedAt != null) Text(kTimeFmt.format(_updatedAt!), style: style),
      ],
    );
  }

  List<Widget> _forecastSection(
      BuildContext context, double limit, String aircraftName, bool hasLimit) {
    final now = _currentHour();
    if (now == null) {
      if (_error != null) {
        return [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                children: [
                  const Icon(Icons.cloud_off, size: 40),
                  const SizedBox(height: 8),
                  Text(_error!, textAlign: TextAlign.center),
                  const SizedBox(height: 12),
                  FilledButton.icon(
                    onPressed: _loading ? null : _load,
                    icon: const Icon(Icons.refresh),
                    label: const Text('Reintentar'),
                  ),
                ],
              ),
            ),
          ),
        ];
      }
      return const [
        Padding(
          padding: EdgeInsets.symmetric(vertical: 48),
          child: Center(child: CircularProgressIndicator()),
        ),
      ];
    }

    final upcoming = _hours!.where((h) => !h.time.isBefore(now.time)).toList();
    final go = _status(now, limit);
    final theme = Theme.of(context);

    return [
      // Semáforo
      Card(
        color: go.background,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              CircleAvatar(
                radius: 26,
                backgroundColor: go.color,
                child: Icon(go.icon, color: Colors.white, size: 28),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(go.label,
                        style: theme.textTheme.titleLarge
                            ?.copyWith(fontWeight: FontWeight.w800, color: go.text)),
                    const SizedBox(height: 2),
                    Text(_reason(now, limit, aircraftName),
                        style: theme.textTheme.bodyMedium?.copyWith(color: const Color(0xFF2E3236))),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
      if (!hasLimit)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(
            'Usando un límite de ${_defaultWindLimitKmh.toStringAsFixed(0)} km/h. '
            'Configura el viento máximo de tu dron en Hangar → editar aeronave.',
            style: theme.textTheme.bodySmall,
          ),
        ),
      const SizedBox(height: 16),
      _title(context, 'Ahora'),
      GridView.count(
        crossAxisCount: 2,
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        mainAxisSpacing: 12,
        crossAxisSpacing: 12,
        childAspectRatio: 1.45,
        children: [
          _metric(context, 'Temperatura', '${now.tempC.toStringAsFixed(0)} °C',
              WeatherService.describe(now.weatherCode)),
          _metric(context, 'Viento a 10 m', '${now.wind10Kmh.toStringAsFixed(0)} km/h',
              now.windFrom),
          _metric(context, 'Viento a 120 m', '${now.wind120Kmh.toStringAsFixed(0)} km/h',
              'Altura de vuelo'),
          _metric(context, 'Ráfagas', '${now.gustKmh.toStringAsFixed(0)} km/h',
              'Límite: ${limit.toStringAsFixed(0)} km/h'),
        ],
      ),
      const SizedBox(height: 8),
      Row(
        children: [
          Expanded(child: _small(context, 'Lluvia', '${now.precipProb.toStringAsFixed(0)} %')),
          const SizedBox(width: 8),
          Expanded(
              child: _small(context, 'Visibilidad',
                  '${(now.visibilityM / 1000).toStringAsFixed(now.visibilityM < 10000 ? 1 : 0)} km')),
          const SizedBox(width: 8),
          Expanded(child: _small(context, 'Nubes', '${now.cloudCover.toStringAsFixed(0)} %')),
        ],
      ),
      const SizedBox(height: 8),
      _kpCard(context, KpService.at(_kp, now.time)),
      const SizedBox(height: 16),
      _title(context, 'Pronóstico por horas'),
      Card(
        child: SizedBox(
          height: 150,
          child: ListView.builder(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
            itemCount: upcoming.length,
            itemBuilder: (_, i) {
              final h = upcoming[i];
              final s = _status(h, limit);
              return SizedBox(
                width: 52,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(kTimeFmt.format(h.time), style: theme.textTheme.labelSmall),
                    Text('${h.tempC.toStringAsFixed(0)}°',
                        style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
                    Tooltip(
                      message: s.label,
                      child: CircleAvatar(radius: 7, backgroundColor: s.color),
                    ),
                    Text(h.wind120Kmh.toStringAsFixed(0),
                        style: theme.textTheme.labelMedium?.copyWith(fontWeight: FontWeight.w700)),
                    Text(h.gustKmh.toStringAsFixed(0), style: theme.textTheme.labelSmall),
                    Text(
                      KpService.at(_kp, h.time) == null
                          ? 'Kp –'
                          : 'Kp ${KpService.at(_kp, h.time)!.kp.toStringAsFixed(0)}',
                      style: theme.textTheme.labelSmall,
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
      const SizedBox(height: 4),
      Wrap(
        spacing: 12,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          for (final s in _Go.values)
            Row(mainAxisSize: MainAxisSize.min, children: [
              CircleAvatar(radius: 5, backgroundColor: s.color),
              const SizedBox(width: 4),
              Text(s == _Go.ok ? 'Apto' : s == _Go.caution ? 'Precaución' : 'No volar',
                  style: theme.textTheme.bodySmall),
            ]),
          Text('Viento 120 m / ráfaga (km/h) / índice Kp', style: theme.textTheme.bodySmall),
        ],
      ),
      const SizedBox(height: 12),
      Card(
        color: theme.colorScheme.primaryContainer,
        child: ListTile(
          leading: Icon(Icons.schedule, color: theme.colorScheme.onPrimaryContainer),
          title: Text('Mejor ventana para volar',
              style: TextStyle(color: theme.colorScheme.onPrimaryContainer)),
          subtitle: Text(
            _bestWindow(upcoming, limit),
            style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w800, color: theme.colorScheme.onPrimaryContainer),
          ),
        ),
      ),
    ];
  }

  /// Tarjeta del índice Kp actual: verde < 4, amarillo 4, rojo ≥ 5.
  Widget _kpCard(BuildContext context, KpPoint? kp) {
    final t = Theme.of(context).textTheme;
    if (kp == null) {
      return Card(
        margin: EdgeInsets.zero,
        child: ListTile(
          leading: const Icon(Icons.public_off),
          title: const Text('Índice Kp no disponible'),
          subtitle: Text(_kp == null
              ? 'No se pudo consultar NOAA. Revisa antes de volar.'
              : 'NOAA no tiene dato para esta hora.'),
        ),
      );
    }
    final go = kp.kp >= 5 ? _Go.no : kp.kp >= 4 ? _Go.caution : _Go.ok;
    return Card(
      margin: EdgeInsets.zero,
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor: go.color,
          child: Text(kp.kp.toStringAsFixed(0),
              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
        ),
        title: Text('Índice Kp ${kp.kp.toStringAsFixed(1)} · ${kp.level}',
            style: t.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
        subtitle: Text('${kp.gpsEffect}. Dato ${kp.kindLabel} de NOAA.'),
      ),
    );
  }

  Widget _title(BuildContext context, String text) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Text(text, style: Theme.of(context).textTheme.titleMedium),
      );

  Widget _metric(BuildContext context, String label, String value, String hint) {
    final t = Theme.of(context).textTheme;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(label, style: t.bodySmall),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(value, style: t.headlineSmall?.copyWith(fontWeight: FontWeight.w800)),
            ),
            Text(hint, style: t.bodySmall, maxLines: 1, overflow: TextOverflow.ellipsis),
          ],
        ),
      ),
    );
  }

  Widget _small(BuildContext context, String label, String value) {
    final t = Theme.of(context).textTheme;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: t.bodySmall),
            Text(value, style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
          ],
        ),
      ),
    );
  }
}
