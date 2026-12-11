import '../utils/clipboard_safe.dart';
import 'paste_field_button.dart';
import '../utils/open_maps.dart';
import '../utils/location_help.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'paste_icon.dart';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

/// Dirección + coordenadas de un cliente. Las coordenadas se pueden escribir
/// a mano, tomar con el GPS del dispositivo (lo que hace el vendedor en
/// campo) o buscar a partir de la dirección. Despacho las usa para la ruta.
class ClientLocationFields extends StatefulWidget {
  final TextEditingController address;
  /// Si se pasa, se muestra primero la dirección fiscal (RIF) y `address` pasa a ser la de despacho.
  final TextEditingController? fiscal;
  final TextEditingController lat;
  final TextEditingController lng;

  /// La dirección de despacho es obligatoria.
  final bool requireDelivery;

  /// Campo opcional (p. ej. el vendedor) que va al inicio de la misma línea.
  final Widget? leading;

  /// Marca de autoguardado por campo (claves: fiscal, address, lat, lng).
  final InputDecoration Function(String key, InputDecoration base)? decorate;
  const ClientLocationFields({super.key, required this.address, this.fiscal, required this.lat, required this.lng, this.leading, this.requireDelivery = false, this.decorate});

  /// Convierte el texto de un campo de coordenada; null si está vacío o es inválido.
  static double? parseCoord(String raw) => double.tryParse(raw.trim().replaceAll(',', '.'));

  static String? validateLat(String? v) {
    if (v == null || v.trim().isEmpty) return null;
    final d = parseCoord(v);
    return d == null || d < -90 || d > 90 ? 'Latitud entre -90 y 90' : null;
  }

  static String? validateLng(String? v) {
    if (v == null || v.trim().isEmpty) return null;
    final d = parseCoord(v);
    return d == null || d < -180 || d > 180 ? 'Longitud entre -180 y 180' : null;
  }

  @override
  State<ClientLocationFields> createState() => _ClientLocationFieldsState();
}

class _ClientLocationFieldsState extends State<ClientLocationFields> {
  bool _locating = false;
  bool _searching = false;
  bool _resolving = false;
  final _link = TextEditingController();

  @override
  void dispose() {
    _link.dispose();
    super.dispose();
  }

  /// Coordenadas dentro de un texto: enlaces de Google Maps completos (pin exacto !3d…!4d…, @lat,lng, ?q=lat,lng) o simplemente «7.81, -72.22».
  static (double, double)? coordsIn(String text) {
    final t = Uri.decodeFull(text);
    for (final re in [
      RegExp(r'!3d(-?\d+\.\d+)!4d(-?\d+\.\d+)'),
      RegExp(r'[?&](?:q|ll|query|destination|center|daddr)=(-?\d+\.\d+),\s*(-?\d+\.\d+)'),
      RegExp(r'@(-?\d+\.\d+),(-?\d+\.\d+)'),
      RegExp(r'^\s*(-?\d+(?:\.\d+)?)\s*[,;]\s*(-?\d+(?:\.\d+)?)\s*$'),
      RegExp(r'^\s*(-?\d+\.\d+)\s+(-?\d+\.\d+)\s*$'),
    ]) {
      final m = re.firstMatch(t);
      if (m != null) {
        final a = double.parse(m.group(1)!), b = double.parse(m.group(2)!);
        if (a >= -90 && a <= 90 && b >= -180 && b <= 180) return (a, b);
      }
    }
    return null;
  }

  /// Pega lo que haya en el portapapeles: «7.81, -72.22» o un enlace de Google Maps, y llena latitud y longitud de una vez.
  Future<void> _pasteClipboard() async {
    // el navegador (p. ej. Safari) a veces no deja leer el portapapeles: entonces se pide pegarlo en un cuadro
    final text = await readClipboardOrAsk(context, hint: 'Enlace de Google Maps o coordenadas');
    if (text.trim().isEmpty || !mounted) return;
    await _fromLink(text);
  }

  /// Saca las coordenadas de lo que el cliente envió: un enlace de Google Maps (también los cortos de maps.app.goo.gl) o las coordenadas escritas.
  Future<void> _fromLink(String raw) async {
    final text = raw.trim();
    if (text.isEmpty || _resolving) return;
    final local = coordsIn(text);
    if (local != null) {
      _setCoords(local.$1, local.$2);
      _link.clear();
      _msg('Coordenadas tomadas del enlace.');
      return;
    }
    final found = RegExp(r'(https?://[^\s<>"]+|(?:maps\.app\.goo\.gl|goo\.gl/maps|g\.co/kgs|(?:www\.)?google\.[a-z.]+/maps)[^\s<>"]*)', caseSensitive: false).firstMatch(text)?.group(1);
    if (found == null) {
      _msg('No encontré un enlace de Google Maps ni coordenadas en lo que pegaste.');
      return;
    }
    final link = found.replaceAll(RegExp(r'[).,;]+$'), '');
    // el enlace completo también puede traer las coordenadas
    final inLink = coordsIn(link);
    if (inLink != null) {
      _setCoords(inLink.$1, inLink.$2);
      _link.clear();
      _msg('Coordenadas tomadas del enlace.');
      return;
    }
    setState(() => _resolving = true);
    try {
      final r = await Supabase.instance.client.functions.invoke('resolve-maps-link', body: {'url': link.startsWith('http') ? link : 'https://$link'});
      final d = r.data is Map ? Map<String, dynamic>.from(r.data as Map) : <String, dynamic>{};
      if (d['lat'] == null) {
        _msg('${d['error'] ?? 'No se encontraron coordenadas en ese enlace'}');
      } else {
        _setCoords((d['lat'] as num).toDouble(), (d['lng'] as num).toDouble(), address: d['place'] as String?);
        _link.clear();
        _msg('Ubicación tomada del enlace${d['place'] == null ? '' : ': ${d['place']}'}');
      }
    } on FunctionException catch (e) {
      final det = e.details;
      _msg(det is Map && det['error'] != null ? '${det['error']}' : 'No se pudo leer el enlace.');
    } catch (e) {
      _msg('No se pudo leer el enlace: $e');
    } finally {
      if (mounted) setState(() => _resolving = false);
    }
  }

  void _msg(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  /// [address]: la dirección que ya trae el enlace de Google Maps (nombre del lugar y dirección); si no viene, se busca la de las coordenadas.
  void _setCoords(double lat, double lng, {String? address}) {
    widget.lat.text = lat.toStringAsFixed(6);
    widget.lng.text = lng.toStringAsFixed(6);
    setState(() {});
    // la dirección de despacho se rellena sola con la dirección real (si todavía está vacía)
    if (widget.address.text.trim().isEmpty) {
      if ((address ?? '').trim().isNotEmpty && coordsIn(address!) == null) {
        widget.address.text = address!.trim();
        setState(() {});
      } else {
        _fillAddress(lat, lng, silent: true);
      }
    }
  }

  bool _addressing = false;

  /// Busca la dirección que corresponde a las coordenadas (OpenStreetMap) y la pone en «Dirección de despacho».
  Future<void> _fillAddress(double lat, double lng, {bool silent = false}) async {
    if (_addressing) return;
    setState(() => _addressing = true);
    try {
      final uri = Uri.https('nominatim.openstreetmap.org', '/reverse', {'format': 'jsonv2', 'lat': '$lat', 'lon': '$lng', 'zoom': '18', 'accept-language': 'es'});
      final res = await http.get(uri);
      final j = res.statusCode == 200 ? jsonDecode(res.body) as Map<String, dynamic> : <String, dynamic>{};
      final text = '${j['display_name'] ?? ''}'.trim();
      if (text.isEmpty) {
        if (!silent) _msg('No se encontró una dirección para esas coordenadas.');
        return;
      }
      if (!mounted) return;
      widget.address.text = text;
      if (!silent) _msg('Dirección tomada de las coordenadas.');
    } catch (e) {
      if (!silent) _msg('No se pudo buscar la dirección: $e');
    } finally {
      if (mounted) setState(() => _addressing = false);
    }
  }

  Future<void> _useGps() async {
    setState(() => _locating = true);
    try {
      if (kIsWeb) {
        // En el navegador (iPhone/Android) se pide la posición directo, sin consultas previas: así el aviso de permiso sale
        // en el mismo toque. Si estaba bloqueado, se explica cómo activarlo.
        try {
          final pos = await Geolocator.getCurrentPosition(locationSettings: const LocationSettings(accuracy: LocationAccuracy.high));
          _setCoords(pos.latitude, pos.longitude);
        } on PermissionDeniedException {
          if (mounted) await showLocationHelp(context);
        } on LocationServiceDisabledException {
          _msg('Activa la ubicación del dispositivo para capturarla.');
        }
        return;
      }
      if (!await Geolocator.isLocationServiceEnabled()) {
        _msg('Activa la ubicación del dispositivo para capturarla.');
        return;
      }
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) perm = await Geolocator.requestPermission();
      if (perm == LocationPermission.denied || perm == LocationPermission.deniedForever) {
        if (mounted) await showLocationHelp(context);
        return;
      }
      final pos = await Geolocator.getCurrentPosition();
      _setCoords(pos.latitude, pos.longitude);
    } catch (e) {
      _msg('No se pudo obtener la ubicación: $e');
    } finally {
      if (mounted) setState(() => _locating = false);
    }
  }

  Future<void> _searchAddress() async {
    final q = widget.address.text.trim();
    if (q.isEmpty) {
      _msg('Escribe primero la dirección.');
      return;
    }
    setState(() => _searching = true);
    try {
      final uri = Uri.https('nominatim.openstreetmap.org', '/search',
          {'format': 'json', 'limit': '1', 'countrycodes': 've', 'q': q});
      final res = await http.get(uri);
      final list = res.statusCode == 200 ? jsonDecode(res.body) as List : const [];
      if (list.isEmpty) {
        _msg('No se encontró esa dirección. Pon las coordenadas a mano o usa tu ubicación.');
        return;
      }
      _setCoords(double.parse(list.first['lat'] as String), double.parse(list.first['lon'] as String));
    } catch (e) {
      _msg('No se pudo buscar la dirección: $e');
    } finally {
      if (mounted) setState(() => _searching = false);
    }
  }

  Future<void> _openMap() async {
    final lat = ClientLocationFields.parseCoord(widget.lat.text);
    final lng = ClientLocationFields.parseCoord(widget.lng.text);
    if (lat == null || lng == null) return;
    await openMapsUrl(Uri.parse('https://www.google.com/maps?q=$lat,$lng'));
  }

  InputDecoration _d(String key, InputDecoration base) => widget.decorate == null ? base : widget.decorate!(key, base);

  @override
  Widget build(BuildContext context) {
    final has = ClientLocationFields.parseCoord(widget.lat.text) != null &&
        ClientLocationFields.parseCoord(widget.lng.text) != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (widget.fiscal != null) ...[
          TextFormField(
            controller: widget.fiscal,
            decoration: _d(
                'fiscal',
                InputDecoration(
                  labelText: 'Dirección fiscal (RIF)',
                  prefixIcon: const Icon(Icons.location_on_outlined),
                  hintText: 'Calle, sector, ciudad',
                  suffixIcon: PasteFieldButton(controller: widget.fiscal!),
                )),
            textCapitalization: TextCapitalization.sentences,
            maxLines: 2,
            minLines: 1,
          ),
          const SizedBox(height: 10),
        ],
        LayoutBuilder(builder: (context, c) {
          final wide = c.maxWidth >= 700;
          final addressField = TextFormField(
            controller: widget.address,
            validator: widget.requireDelivery ? (v) => (v == null || v.trim().isEmpty) ? 'La dirección de despacho es obligatoria' : null : null,
            decoration: _d('address', InputDecoration(
              labelText: widget.fiscal != null ? 'Dirección de despacho' : 'Dirección',
              prefixIcon: const Icon(Icons.local_shipping_outlined),
              hintText: 'Calle, sector, ciudad',
              suffixIcon: Row(mainAxisSize: MainAxisSize.min, children: [
                PasteFieldButton(controller: widget.address, onChanged: () => setState(() {})),
                if (widget.fiscal != null)
                  IconButton(
                    tooltip: 'Igual a la dirección fiscal',
                    icon: const Icon(Icons.content_copy_outlined, size: 18),
                    onPressed: () => setState(() => widget.address.text = widget.fiscal!.text),
                  ),
              ]),
            )),
            textCapitalization: TextCapitalization.sentences,
            maxLines: 2,
          );
          final latField = TextFormField(
            controller: widget.lat,
            decoration: _d('lat', const InputDecoration(labelText: 'Latitud', hintText: '7.766400')),
            keyboardType: TextInputType.text, // el teclado numérico del iPhone no trae el «-»
            validator: ClientLocationFields.validateLat,
            onChanged: (v) {
              final c = coordsIn(v);
              if (c != null && v.contains(RegExp(r'[,;\s]'))) {
                widget.lat.text = c.$1.toString();
                widget.lng.text = c.$2.toString();
              }
              setState(() {});
            },
          );
          final lngField = TextFormField(
            controller: widget.lng,
            decoration: _d('lng', const InputDecoration(labelText: 'Longitud', hintText: '-72.225000')),
            keyboardType: TextInputType.text, // el teclado numérico del iPhone no trae el «-»
            validator: ClientLocationFields.validateLng,
            onChanged: (_) => setState(() {}),
          );
          if (wide) {
            // vendedor/zona a la izquierda y la dirección de despacho a la derecha (con espacio para verla completa); latitud y longitud debajo
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (widget.leading != null) ...[Expanded(flex: 4, child: widget.leading!), const SizedBox(width: 12)],
                    Expanded(flex: 7, child: addressField),
                  ],
                ),
                const SizedBox(height: 10),
                Row(children: [Expanded(child: latField), const SizedBox(width: 12), Expanded(child: lngField)]),
              ],
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (widget.leading != null) ...[widget.leading!, const SizedBox(height: 10)],
              addressField,
              const SizedBox(height: 10),
              Row(children: [Expanded(child: latField), const SizedBox(width: 12), Expanded(child: lngField)]),
            ],
          );
        }),
        const SizedBox(height: 10),
        // el cliente suele mandar la ubicación como enlace de Google Maps: se pega aquí y se sacan las coordenadas
        TextField(
          controller: _link,
          enabled: !_resolving,
          keyboardType: TextInputType.url,
          decoration: InputDecoration(
            labelText: 'Enlace de Google Maps (opcional)',
            hintText: 'Pega aquí el enlace que te envió el cliente',
            prefixIcon: const Icon(Icons.link_rounded),
            helperText: 'Ej.: https://maps.app.goo.gl/… · también sirven «7.81, -72.22»',
            suffixIcon: _resolving
                ? const Padding(padding: EdgeInsets.all(12), child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)))
                : IconButton(tooltip: 'Pegar', icon: const PasteIcon(), onPressed: _pasteClipboard),
          ),
          onChanged: (v) {
            // al pegar un enlace completo se extrae solo
            if (v.trim().length > 12 && (v.contains('goo.gl') || v.contains('google.com/maps'))) _fromLink(v);
          },
          onSubmitted: _fromLink,
        ),
        const SizedBox(height: 8),
        // cada fila de botones va en UNA sola línea: los textos se reducen un poco si hace falta (nunca saltan de línea)
        Builder(builder: (context) {
          Widget btn(VoidCallback? onTap, Widget icon, String label) => Expanded(
                child: OutlinedButton.icon(
                  onPressed: onTap,
                  style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10), visualDensity: VisualDensity.compact),
                  icon: icon,
                  label: FittedBox(fit: BoxFit.scaleDown, child: Text(label, maxLines: 1, softWrap: false)),
                ),
              );
          const spin = SizedBox(height: 16, width: 16, child: CircularProgressIndicator(strokeWidth: 2));
          return Column(children: [
            Row(children: [
              btn(_locating ? null : _useGps, _locating ? spin : const Icon(Icons.my_location_rounded, size: 18), 'Usar mi ubicación'),
              const SizedBox(width: 8),
              btn(_searching ? null : _searchAddress, _searching ? spin : const Icon(Icons.search_rounded, size: 18), 'Buscar por la dirección'),
            ]),
            if (has) ...[
              const SizedBox(height: 6),
              Row(children: [
                btn(
                    _addressing
                        ? null
                        : () => _fillAddress(ClientLocationFields.parseCoord(widget.lat.text)!, ClientLocationFields.parseCoord(widget.lng.text)!),
                    _addressing ? spin : const Icon(Icons.edit_location_alt_outlined, size: 18),
                    'Dirección desde las coordenadas'),
                const SizedBox(width: 8),
                btn(_openMap, const Icon(Icons.map_outlined, size: 18), 'Ver en el mapa'),
              ]),
            ],
          ]);
        }),
      ],
    );
  }
}
