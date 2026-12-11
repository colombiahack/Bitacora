import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../../core/errors/aero_exception.dart';
import '../../../core/services/location_service.dart';
import '../../../core/widgets/ui_helpers.dart';

/// Visor Geográfico UAS de la Aeronáutica Civil de Colombia (ZNVD, aeropuertos,
/// helipuertos, áreas AIP y demás restricciones), embebido en la app.
///
/// Enlace oficial publicado por la Aerocivil en
/// https://www.aerocivil.gov.co/autoridad_aeronautica/publicaciones/3958/aviacion-no-tripulada-uasdrones/
class AirspaceMapPage extends StatefulWidget {
  const AirspaceMapPage({super.key});

  static const String _appId = 'b4be4d501c8d4bcabd0c35297521c16e';
  static const String _base =
      'https://aerocivil.maps.arcgis.com/apps/instant/media/index.html';

  /// Vista inicial que usa la Aerocivil (Bogotá, zoom 10).
  static Uri viewerUri({double lat = 4.7377, double lng = -74.3578, int level = 10}) =>
      Uri.parse('$_base?appid=$_appId&center=$lng;$lat&level=$level');

  @override
  State<AirspaceMapPage> createState() => _AirspaceMapPageState();
}

class _AirspaceMapPageState extends State<AirspaceMapPage> {
  late final WebViewController _web;
  Uri _current = AirspaceMapPage.viewerUri();
  int _progress = 0;
  String? _error;
  bool _locating = false;

  @override
  void initState() {
    super.initState();
    _web = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageStarted: (_) => _safeSetState(() {
            _error = null;
            _progress = 0;
          }),
          onProgress: (p) => _safeSetState(() => _progress = p),
          onPageFinished: (_) => _safeSetState(() => _progress = 100),
          onWebResourceError: (e) {
            // Solo mostramos el error si falla la página principal, no un recurso suelto.
            if (e.isForMainFrame ?? true) {
              _safeSetState(() => _error = e.description);
            }
          },
        ),
      )
      ..loadRequest(_current);
  }

  void _safeSetState(VoidCallback fn) {
    if (mounted) setState(fn);
  }

  void _load(Uri uri) {
    _current = uri;
    _web.loadRequest(uri);
  }

  /// Centra el visor en la posición GPS actual del piloto.
  Future<void> _centerOnMe() async {
    setState(() => _locating = true);
    try {
      final pos = await const LocationService().getCurrentCoordinates();
      _load(AirspaceMapPage.viewerUri(lat: pos.latitude, lng: pos.longitude, level: 15));
    } on AeroException catch (e) {
      if (mounted) showSnack(context, e.message);
    } finally {
      if (mounted) setState(() => _locating = false);
    }
  }

  Future<void> _openExternal() async {
    final ok = await launchUrl(_current, mode: LaunchMode.externalApplication);
    if (!ok && mounted) showSnack(context, 'No se pudo abrir el navegador.');
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      // El botón "atrás" navega dentro del visor antes de cerrar la pantalla.
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (await _web.canGoBack()) {
          await _web.goBack();
        } else if (context.mounted) {
          Navigator.of(context).pop();
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Visor geográfico UAS'),
          actions: [
            IconButton(
              tooltip: 'Centrar en mi ubicación',
              onPressed: _locating ? null : _centerOnMe,
              icon: _locating
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.my_location),
            ),
            PopupMenuButton<String>(
              onSelected: (v) {
                if (v == 'reload') _web.reload();
                if (v == 'home') _load(AirspaceMapPage.viewerUri());
                if (v == 'browser') _openExternal();
              },
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'reload', child: Text('Recargar')),
                PopupMenuItem(value: 'home', child: Text('Vista inicial')),
                PopupMenuItem(value: 'browser', child: Text('Abrir en el navegador')),
              ],
            ),
          ],
          bottom: _progress < 100 && _error == null
              ? PreferredSize(
                  preferredSize: const Size.fromHeight(3),
                  child: LinearProgressIndicator(value: _progress / 100),
                )
              : null,
        ),
        // SafeArea: el mapa termina encima de la barra de navegación del
        // teléfono, para que botones como "ACEPTO" no queden tapados.
        body: SafeArea(
          top: false,
          child: Stack(
            children: [
              WebViewWidget(controller: _web),
              if (_error != null)
                Positioned.fill(
                  child: ColoredBox(
                    color: Theme.of(context).colorScheme.surface,
                    child: _ErrorView(
                      message: _error!,
                      onRetry: () => _load(_current),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ErrorView extends StatelessWidget {
  const _ErrorView({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.cloud_off, size: 48),
            const SizedBox(height: 12),
            Text(
              'No se pudo cargar el visor',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            Text(
              'El visor de la Aerocivil necesita conexión a internet.\n$message',
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: onRetry,
              icon: const Icon(Icons.refresh),
              label: const Text('Reintentar'),
            ),
          ],
        ),
      ),
    );
  }
}
