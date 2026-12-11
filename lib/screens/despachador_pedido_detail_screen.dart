import '../utils/sku_label.dart';
import '../utils/safe_pick.dart';
import '../widgets/client_favor.dart';
import '../widgets/signature_pad.dart';
import '../utils/open_maps.dart';
import 'dart:async';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:image_picker/image_picker.dart';
import '../models/client.dart';
import '../models/pedido_bulto.dart';
import '../models/role_delivery_item.dart';
import '../services/live_location.dart';
import '../services/offline_actions.dart';
import '../services/offline_despachador.dart';
import '../services/offline_store.dart';
import '../services/supabase_service.dart';
import '../widgets/client_photo_field.dart' show showClientPhoto;
import 'delivery_scan_screen.dart';

/// Detalle de entrega para el Despachador: dirección del cliente con
/// botón para abrir la navegación en Google Maps, punto de referencia,
/// y foto de la entrega antes de marcar el pedido como entregado.
class DespachadorPedidoDetailScreen extends StatefulWidget {
  final int pedidoId;
  /// Otros pedidos de este mismo cliente en la misma ruta (p. ej. "Pedido #123 · Pendiente"), para avisar
  /// que no quede uno sin entregar por pasarlo por alto (dos tarjetas iguales son fáciles de confundir).
  final List<String> otherOrdersSameClient;
  const DespachadorPedidoDetailScreen({super.key, required this.pedidoId, this.otherOrdersSameClient = const []});

  @override
  State<DespachadorPedidoDetailScreen> createState() => _DespachadorPedidoDetailScreenState();
}

class _DespachadorPedidoDetailScreenState extends State<DespachadorPedidoDetailScreen> {
  dynamic _delivery; // record from getRolePedidoDelivery
  bool _loading = true;
  bool _busy = false;
  String? _loadError;
  final _referenceCtrl = TextEditingController();
  XFile? _photo;
  Uint8List? _photoBytes;
  List<RoleDeliveryItem> _deliveryItems = [];
  bool _scanRequired = true; // false: sin escaneo, se escribe la cantidad entregada de cada artículo
  List<PedidoBulto> _bultos = []; // bultos armados en Almacén (se muestran cuando no se escanea)

  // Lo que se hizo sin señal y todavía no llega al servidor (se sincroniza solo, ver PendingActions/DeliveryOverrides).
  String? _statusOverride;
  Map<String, dynamic>? _deliveredOverride;
  bool get _pendingSync => _statusOverride != null || _deliveredOverride != null;
  String? get _status => _statusOverride ?? (_delivery?.status as String?);

  bool get _allItemsVerified => _deliveryItems.isNotEmpty && _deliveryItems.every((i) => i.isComplete);

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _referenceCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      // Las líneas se piden a la vez que el pedido; solo se usan si va en ruta.
      final (data, allItems, scanRequired, bultos) = await (
        SupabaseService.getRolePedidoDelivery(widget.pedidoId),
        SupabaseService.getRoleDeliveryItems(widget.pedidoId).then<List<RoleDeliveryItem>>((v) => v, onError: (_) => <RoleDeliveryItem>[]),
        SupabaseService.getPedidoScanRequired(),
        SupabaseService.getRolePedidoBultos(widget.pedidoId).then<List<PedidoBulto>>((v) => v, onError: (_) => <PedidoBulto>[]),
      ).wait;
      // Lo que se hizo sin señal y todavía no se sincronizó (ver DeliveryOverrides): se aplica encima de lo que
      // diga el servidor, para que la pantalla no "retroceda" a medio camino de que PendingActions lo envíe solo.
      final override = await DeliveryOverrides.get(widget.pedidoId);
      final statusOverride = override?['status'] as String?;
      final deliveredOverride = override?['delivered'] as Map?;
      final effectiveStatus = statusOverride ?? data?.status;
      var items = data != null && effectiveStatus == 'en_ruta' ? allItems : <RoleDeliveryItem>[];
      final itemOverrides = override?['items'] as Map?;
      if (itemOverrides != null && itemOverrides.isNotEmpty) {
        items = [
          for (final it in items)
            itemOverrides.containsKey('${it.id}')
                ? it.withOverride(
                    deliveredQty: ((itemOverrides['${it.id}'] as Map)['qty'] as num).toInt(),
                    reason: (itemOverrides['${it.id}'] as Map)['reason'] as String?,
                    confirmed: (itemOverrides['${it.id}'] as Map)['confirmed'] as bool? ?? false,
                  )
                : it,
        ];
      }
      if (!mounted) return;
      setState(() {
        _delivery = data;
        _scanRequired = scanRequired;
        _bultos = bultos;
        _deliveryItems = items;
        _statusOverride = statusOverride;
        _deliveredOverride = deliveredOverride?.cast<String, dynamic>();
        _referenceCtrl.text = (deliveredOverride?['reference'] as String?) ?? data?.deliveryReference ?? '';
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadError = OfflineStore.isNetworkError(e)
            ? 'Sin señal y todavía no hay una copia guardada de este pedido en el teléfono. Abre este pedido una vez con señal para que quede disponible sin conexión.'
            : '$e'.replaceFirst(RegExp(r'^.*?message: '), '').replaceAll(RegExp(r', code:.*$'), '');
      });
    }
  }

  /// Escaneo continuo del pedido: la cámara queda abierta y cada lectura marca el artículo que corresponde
  /// (pitido + aviso verde) y pasa al siguiente. Evita despachar el pedido equivocado o dejar algo sin entregar.
  Future<void> _openScanner() async {
    if (_busy || _deliveryItems.isEmpty) return;
    await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => DeliveryScanScreen.delivery(
          pedidoId: widget.pedidoId,
          clientName: (_delivery?.clientName as String?) ?? 'Cliente',
          items: _deliveryItems,
        ),
      ),
    );
    if (mounted) await _load();
  }

  /// Sin escaneo: se escribe la cantidad entregada de cada artículo, uno tras otro (o solo el que se tocó).
  Future<void> _confirmManual({RoleDeliveryItem? only}) async {
    if (_busy || _deliveryItems.isEmpty) return;
    final list = only != null ? [only] : _deliveryItems.where((i) => !i.isComplete).toList();
    for (var k = 0; k < list.length; k++) {
      if (!mounted) return;
      final q = await _askQty(list[k], hasNext: only == null && k < list.length - 1);
      if (q == null) break;
      try {
        await SupabaseService.setRoleDeliveryItemQty(pedidoId: widget.pedidoId, itemId: list[k].id, qty: q.qty, reason: q.reason);
      } catch (e) {
        if (!OfflineStore.isNetworkError(e)) {
          if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e'.replaceFirst(RegExp(r'^.*?message: '), '').replaceAll(RegExp(r', code:.*$'), ''))));
          break;
        }
        // sin señal: queda guardado en el teléfono y se muestra igual; se sincroniza solo al volver internet
        final confirmed = q.qty >= list[k].quantity || (q.reason != null && q.reason!.isNotEmpty);
        await DeliveryOverrides.setItem(widget.pedidoId, list[k].id, qty: q.qty, reason: q.reason, confirmed: confirmed);
        await PendingActions.instance.add(
          PendingAction(
            ref: OfflineStore.newId(),
            userId: SupabaseService.currentUserId ?? '',
            kind: 'delivery_item_qty',
            label: 'Pedido #${widget.pedidoId} · ${list[k].productName}',
            createdAt: DateTime.now(),
            payload: {'pedidoId': widget.pedidoId, 'itemId': list[k].id, 'qty': q.qty, 'reason': q.reason},
          ),
          replaceKey: 'ditem_${widget.pedidoId}_${list[k].id}',
        );
      }
    }
    if (mounted) await _load();
  }

  Future<({int qty, String? reason})?> _askQty(RoleDeliveryItem it, {required bool hasNext}) {
    final ctrl = TextEditingController(text: it.quantity.toString()); // por omisión, se entrega todo lo esperado
    final reasonCtrl = TextEditingController(text: it.noEntregaReason ?? '');
    String? error;
    return showDialog<({int qty, String? reason})>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) {
          final v = int.tryParse(ctrl.text.trim());
          final partial = v != null && v < it.quantity;
          void save() {
            if (v == null || v < 0 || v > it.quantity) {
              setD(() => error = 'Escribe una cantidad de 0 a ${it.quantity}');
              return;
            }
            final reason = reasonCtrl.text.trim();
            if (v < it.quantity && reason.isEmpty) {
              setD(() => error = 'Escribe el motivo por el que no se entrega completo (el cliente lo rechazó, se tomó mal el pedido, etc.)');
              return;
            }
            Navigator.pop(ctx, (qty: v, reason: v < it.quantity ? reason : null));
          }

          final pk = _packagesOf(it);
          return AlertDialog(
            title: Text(skuName(it.productSku, it.productName), style: const TextStyle(fontSize: 15)),
            content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('SKU ${it.productSku} · a entregar: ${it.quantity}', style: TextStyle(fontSize: 12.5, color: Theme.of(ctx).colorScheme.onSurfaceVariant)),
              if (pk.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text('Va empacado en: ${pk.map((b) => 'bulto ${b.number}').join(', ')}', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Color(0xFF2563EB))),
                ),
              const SizedBox(height: 12),
              TextField(
                controller: ctrl,
                autofocus: true,
                keyboardType: TextInputType.number,
                onChanged: (_) => setD(() => error = null),
                decoration: InputDecoration(labelText: 'Cantidad entregada', border: const OutlineInputBorder(), isDense: true, errorText: error),
                onSubmitted: (_) => save(),
              ),
              if (partial) ...[
                const SizedBox(height: 10),
                Text(
                  v == 0 ? 'No se entrega nada de este artículo. ¿Por qué?' : 'Se entrega menos de lo esperado. ¿Por qué?',
                  style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: Color(0xFFB91C1C)),
                ),
                const SizedBox(height: 6),
                TextField(
                  controller: reasonCtrl,
                  maxLines: 2,
                  decoration: const InputDecoration(
                    hintText: 'Ej: el cliente lo rechazó, la vendedora tomó mal el pedido...',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
              ],
            ]),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx), child: Text(hasNext ? 'Parar' : 'Cancelar')),
              FilledButton(onPressed: save, child: Text(hasNext ? 'Siguiente' : 'Guardar')),
            ],
          );
        },
      ),
    );
  }

  /// Paquetes (varios artículos juntos en una caja) en los que va un artículo.
  List<PedidoBulto> _packagesOf(RoleDeliveryItem it) => _bultos.where((b) => b.isPackage && b.lines.any((l) => l.itemId == it.id)).toList();

  Future<void> _openMaps() async {
    final lat = _delivery?.clientLat as double?;
    final lng = _delivery?.clientLng as double?;
    final address = _delivery?.clientAddress as String?;

    final String query;
    if (lat != null && lng != null) {
      // Coordenadas exactas: mucho más confiable que buscar por texto.
      query = '$lat,$lng';
    } else if (address != null && address.trim().isNotEmpty) {
      query = address;
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Este cliente no tiene dirección registrada.')));
      await _editLocation();
      return;
    }
    final uri = Uri.parse('https://www.google.com/maps/search/?api=1&query=${Uri.encodeComponent(query)}');
    // Al abrir el mapa para ir hacia el cliente, el pedido sale a ruta solo (así no se olvida): primero se marca
    // "Salir a ruta" (pide compartir la ubicación) y luego se abre el mapa. Si no se pudo, el mapa no se abre.
    if (_status == 'listo_despacho') {
      if (!await _startRoute()) return;
    }
    await openMapsUrl(uri);
  }

  /// Permite escribir/corregir la dirección y, si el despachador ya
  /// está en el sitio (o cerca), capturar sus coordenadas GPS exactas
  /// para que la próxima vez "Abrir en Maps" navegue directo ahí en vez
  /// de depender de que el texto de la dirección sea preciso.
  Future<void> _editLocation() async {
    final clientId = _delivery?.clientId as int?;
    if (clientId == null) return;
    final addressCtrl = TextEditingController(text: _delivery?.clientAddress as String? ?? '');
    double? capturedLat = _delivery?.clientLat as double?;
    double? capturedLng = _delivery?.clientLng as double?;
    bool locating = false;

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModal) => AlertDialog(
          title: const Text('Dirección de entrega'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: addressCtrl,
                maxLines: 2,
                decoration: const InputDecoration(labelText: 'Dirección (texto)'),
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: locating
                    ? null
                    : () async {
                        setModal(() => locating = true);
                        try {
                          final pos = await _captureCurrentLocation();
                          capturedLat = pos?.latitude;
                          capturedLng = pos?.longitude;
                        } finally {
                          setModal(() => locating = false);
                        }
                      },
                icon: locating
                    ? const SizedBox(height: 16, width: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.my_location_rounded, size: 18),
                label: Text(capturedLat != null
                    ? 'Ubicación capturada ✓ (volver a capturar)'
                    : 'Usar mi ubicación actual'),
              ),
              if (capturedLat != null) ...[
                const SizedBox(height: 6),
                Text('Coordenadas: $capturedLat, $capturedLng',
                    style: const TextStyle(fontSize: 11, color: Colors.grey)),
              ],
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Guardar')),
          ],
        ),
      ),
    );

    if (saved != true || !mounted) return;
    try {
      await SupabaseService.updateRoleClientLocation(
        clientId: clientId,
        address: addressCtrl.text.trim().isEmpty ? null : addressCtrl.text.trim(),
        lat: capturedLat,
        lng: capturedLng,
      );
      await _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error: $e')));
    }
  }

  Future<Position?> _captureCurrentLocation() async {
    try {
      final enabled = await Geolocator.isLocationServiceEnabled();
      if (!enabled) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Activa la ubicación del dispositivo para capturarla.')));
        }
        return null;
      }
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied || permission == LocationPermission.deniedForever) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('No se concedió el permiso de ubicación. Actívalo en los ajustes del teléfono para el navegador o la app.')));
        }
        return null;
      }
      return await Geolocator.getCurrentPosition();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('No se pudo obtener la ubicación: $e')));
      }
      return null;
    }
  }

  Future<void> _call() async {
    final phone = _delivery?.clientPhone as String?;
    if (phone == null || phone.trim().isEmpty) return;
    await openLinkSameTab(Uri.parse('tel:${Client.callNumber(phone)}')); // misma pestaña: sin pestaña en blanco
  }

  /// Devuelve true si el pedido quedó "en ruta".
  Future<bool> _startRoute() async {
    // La ubicación en vivo es obligatoria: sin ella no se inicia la ruta (aquí se pide el permiso del navegador).
    if (!await LiveLocation.askAndStart(context)) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Para iniciar la ruta debes compartir tu ubicación.')));
      }
      return false;
    }
    if (!mounted) return false;
    setState(() => _busy = true);
    try {
      try {
        await SupabaseService.advanceRolePedido(widget.pedidoId, 'en_ruta');
      } catch (e) {
        if (!OfflineStore.isNetworkError(e)) rethrow;
        // sin señal: queda guardado en el teléfono y sale a ruta igual; se sincroniza solo al volver internet
        await DeliveryOverrides.setStatus(widget.pedidoId, 'en_ruta');
        await PendingActions.instance.add(PendingAction(
          ref: OfflineStore.newId(),
          userId: SupabaseService.currentUserId ?? '',
          kind: 'pedido_en_ruta',
          label: 'Pedido #${widget.pedidoId} salió a ruta',
          createdAt: DateTime.now(),
          payload: {'pedidoId': widget.pedidoId},
        ));
      }
      await _load();
      return true;
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error: $e')));
      }
      return false;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Uint8List? _signature; // firma del cliente (PNG)
  final TextEditingController _receivedByCtrl = TextEditingController();

  Future<void> _sign() async {
    final png = await showSignatureDialog(context, clientName: _delivery?.clientName as String?);
    if (png != null && mounted) setState(() => _signature = png);
  }

  Future<void> _takePhoto() async {
    final file = await pickImageSafe(source: ImageSource.camera, imageQuality: 70, maxWidth: 1280, maxHeight: 1280);
    if (file == null) return;
    final bytes = await file.readAsBytes();
    if (!mounted) return;
    setState(() {
      _photo = file;
      _photoBytes = bytes;
    });
  }

  Future<void> _markDelivered() async {
    if (!_allItemsVerified) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_scanRequired ? 'Escanea todos los artículos del pedido antes de entregar.' : 'Confirma la cantidad de todos los artículos del pedido antes de entregar.')));
      return;
    }
    if (_signature == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('El cliente debe firmar para confirmar que recibió el pedido.')));
      return;
    }
    if (_photo == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Toma una foto de la entrega antes de confirmar.')));
      return;
    }
    final pending = widget.otherOrdersSameClient.where((o) => !o.contains('Entregado') && !o.contains('Retirado')).toList();
    if (pending.isNotEmpty) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Este cliente tiene otro pedido'),
          content: Text('Antes de irte del cliente, confirma que también vas a entregar: ${pending.join(', ')}.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Ya lo tengo en cuenta')),
          ],
        ),
      );
      if (ok != true) return;
    }
    setState(() => _busy = true);
    final receivedBy = _receivedByCtrl.text.trim().isEmpty ? null : _receivedByCtrl.text.trim();
    final reference = _referenceCtrl.text.trim().isEmpty ? null : _referenceCtrl.text.trim();
    try {
      try {
        final (sigUrl, url) = await (
          SupabaseService.uploadDeliverySignature(_signature!, widget.pedidoId),
          SupabaseService.uploadDeliveryPhoto(_photo!, widget.pedidoId),
        ).wait;
        if (sigUrl == null) throw Exception('No se pudo subir la firma');
        if (url == null) throw Exception('No se pudo subir la foto');
        await SupabaseService.deliverRolePedido(
          pedidoId: widget.pedidoId,
          photoUrl: url,
          signatureUrl: sigUrl,
          receivedBy: receivedBy,
          reference: reference,
        );
      } catch (e) {
        if (!OfflineStore.isNetworkError(e)) rethrow;
        // sin señal: la foto y la firma quedan guardadas en el teléfono; se suben y se confirma la entrega solas al volver internet
        final photoBytes = _photoBytes ?? await _photo!.readAsBytes();
        final localPhoto = await OfflinePhotos.save(photoBytes, 'jpg');
        final localSignature = await OfflinePhotos.save(_signature!, 'png');
        await DeliveryOverrides.setDelivered(widget.pedidoId, reference: reference, receivedBy: receivedBy, localPhoto: localPhoto, localSignature: localSignature);
        await PendingActions.instance.add(
          PendingAction(
            ref: OfflineStore.newId(),
            userId: SupabaseService.currentUserId ?? '',
            kind: 'entrega',
            label: 'Pedido #${widget.pedidoId} entregado',
            createdAt: DateTime.now(),
            payload: {'pedidoId': widget.pedidoId, 'receivedBy': receivedBy, 'reference': reference, 'localPhoto': localPhoto, 'localSignature': localSignature},
          ),
        );
      }
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error: $e')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Foto de la entrega: si todavía no se subió (quedó "local:ID" guardada sin señal, ver [OfflinePhotos])
  /// se lee del teléfono; si ya tiene URL, se muestra como siempre.
  Widget _deliveryPhoto(String url) {
    if (!OfflinePhotos.isLocal(url)) {
      return Image.network(url, height: 200, fit: BoxFit.cover);
    }
    return FutureBuilder(
      future: OfflinePhotos.read(url),
      builder: (context, snap) {
        final ph = snap.data;
        if (ph == null) return const SizedBox(height: 200, child: Center(child: CircularProgressIndicator()));
        return Image.memory(ph.bytes, height: 200, fit: BoxFit.cover);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: Text('Pedido #${widget.pedidoId}')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _delivery == null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      Icon(Icons.cloud_off_rounded, size: 40, color: cs.onSurfaceVariant),
                      const SizedBox(height: 12),
                      Text(_loadError ?? 'No se pudo cargar este pedido.', textAlign: TextAlign.center),
                      const SizedBox(height: 16),
                      FilledButton.icon(onPressed: _load, icon: const Icon(Icons.refresh_rounded), label: const Text('Reintentar')),
                    ]),
                  ),
                )
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    if (_pendingSync)
                      Container(
                        margin: const EdgeInsets.only(bottom: 10),
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                        decoration: BoxDecoration(color: const Color(0xFFE3F2FD), borderRadius: BorderRadius.circular(12), border: Border.all(color: const Color(0xFF90CAF9))),
                        child: const Row(
                          children: [
                            Icon(Icons.cloud_off_rounded, size: 18, color: Color(0xFF0D47A1)),
                            SizedBox(width: 8),
                            Expanded(
                              child: Text('Guardado en el teléfono: se sincronizará solo cuando vuelva la señal',
                                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: Color(0xFF0D47A1))),
                            ),
                          ],
                        ),
                      ),
                    if (widget.otherOrdersSameClient.isNotEmpty)
                      Container(
                        margin: const EdgeInsets.only(bottom: 10),
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(color: const Color(0xFFFFF3CD), borderRadius: BorderRadius.circular(12), border: Border.all(color: const Color(0xFFE6C200))),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Icon(Icons.warning_amber_rounded, color: Color(0xFF8A6D00)),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Text('Este cliente tiene más de un pedido en esta ruta', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13, color: Color(0xFF6B5400))),
                                  const SizedBox(height: 2),
                                  Text(widget.otherOrdersSameClient.join(' · '), style: const TextStyle(fontSize: 12, color: Color(0xFF6B5400))),
                                  const Text('No lo dejes sin entregar.', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Color(0xFF6B5400))),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    PedidoFavorBanner(pedidoId: widget.pedidoId, margin: const EdgeInsets.only(bottom: 10)),
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: cs.surface,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: cs.outlineVariant.withAlpha(120)),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(_delivery.clientName ?? 'Cliente',
                                    style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                              ),
                              IconButton(
                                onPressed: _editLocation,
                                icon: const Icon(Icons.edit_location_alt_outlined, size: 20),
                                tooltip: 'Editar dirección',
                                visualDensity: VisualDensity.compact,
                              ),
                            ],
                          ),
                          if ((_delivery.clientAddress as String?)?.isNotEmpty == true)
                            Text(_delivery.clientAddress, style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
                          if ((_delivery.clientPhotoUrl as String?)?.isNotEmpty == true) ...[
                            const SizedBox(height: 8),
                            InkWell(
                              borderRadius: BorderRadius.circular(10),
                              onTap: () => showClientPhoto(context, _delivery.clientPhotoUrl as String),
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(10),
                                child: Stack(
                                  children: [
                                    Image.network(_delivery.clientPhotoUrl as String,
                                        height: 150, width: double.infinity, fit: BoxFit.cover,
                                        errorBuilder: (_, __, ___) => const SizedBox(height: 60, child: Center(child: Text('No se pudo cargar la foto del local')))),
                                    Positioned(
                                      left: 8,
                                      bottom: 8,
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                        decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(6)),
                                        child: const Text('Foto del local · toca para ampliar',
                                            style: TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w600)),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                          if (_delivery.clientLat != null) ...[
                            const SizedBox(height: 2),
                            Row(
                              children: [
                                const Icon(Icons.gps_fixed_rounded, size: 12, color: Color(0xFF10B981)),
                                const SizedBox(width: 4),
                                Text('Ubicación GPS guardada', style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
                              ],
                            ),
                          ],
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              Expanded(
                                child: OutlinedButton.icon(
                                  onPressed: _openMaps,
                                  icon: const Icon(Icons.map_outlined, size: 18),
                                  label: const Text('Abrir en Maps'),
                                ),
                              ),
                              if ((_delivery.clientPhone as String?)?.isNotEmpty == true) ...[
                                const SizedBox(width: 8),
                                OutlinedButton.icon(
                                  onPressed: _call,
                                  icon: const Icon(Icons.call_outlined, size: 18),
                                  label: const Text('Llamar'),
                                ),
                              ],
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                    if (_status == 'listo_despacho') ...[
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton.icon(
                          onPressed: _busy ? null : _startRoute,
                          icon: const Icon(Icons.local_shipping_outlined),
                          label: const Text('Salir a ruta'),
                        ),
                      ),
                    ] else if (_status == 'en_ruta') ...[
                      Row(
                        children: [
                          const Text('Verificar artículos', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                          const Spacer(),
                          Text(
                            '${_deliveryItems.where((i) => i.isComplete).length}/${_deliveryItems.length}',
                            style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant, fontWeight: FontWeight.w700),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        _scanRequired
                            ? 'Escanea cada artículo para confirmar que es el pedido correcto antes de entregarlo. La cámara se queda abierta: solo apunta a cada código.'
                            : 'Sin escaneo: toca cada artículo (o pulsa el botón de abajo) y escribe la cantidad que entregas.',
                        style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
                      ),
                      if (!_scanRequired && _bultos.any((b) => b.isPackage))
                        Container(
                          margin: const EdgeInsets.only(top: 8),
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(color: const Color(0xFF2563EB).withAlpha(24), borderRadius: BorderRadius.circular(10), border: Border.all(color: const Color(0xFF2563EB).withAlpha(120))),
                          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            const Icon(Icons.inventory_2_rounded, size: 18, color: Color(0xFF2563EB)),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                () {
                                  final pk = _bultos.where((b) => b.isPackage).toList();
                                  return pk.length == 1
                                      ? 'Hay un bulto con productos empacados (bulto ${pk.first.number}): ${pk.first.lines.map((l) => '${l.qty} × ${l.name}').join(', ')}.'
                                      : 'Hay ${pk.length} bultos con productos empacados: ${pk.map((b) => 'bulto ${b.number} (${b.lines.map((l) => '${l.qty} × ${l.name}').join(', ')})').join('; ')}.';
                                }(),
                                style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: Color(0xFF1D4ED8)),
                              ),
                            ),
                          ]),
                        ),
                      const SizedBox(height: 10),
                      if (!_allItemsVerified)
                        SizedBox(
                          width: double.infinity,
                          child: FilledButton.icon(
                            onPressed: _busy ? null : (_scanRequired ? _openScanner : () => _confirmManual()),
                            icon: Icon(_scanRequired ? Icons.qr_code_scanner_rounded : Icons.edit_note_rounded),
                            label: Text(_scanRequired
                                ? (_deliveryItems.any((i) => i.deliveredQty > 0) ? 'Seguir escaneando' : 'Escanear artículos')
                                : (_deliveryItems.any((i) => i.deliveredQty > 0) ? 'Seguir confirmando cantidades' : 'Confirmar cantidades entregadas')),
                          ),
                        )
                      else
                        const Row(children: [
                          Icon(Icons.check_circle_rounded, color: Color(0xFF10B981), size: 20),
                          SizedBox(width: 8),
                          Text('Todos los artículos verificados', style: TextStyle(fontWeight: FontWeight.w800, color: Color(0xFF047857))),
                        ]),
                      const SizedBox(height: 10),
                      ..._deliveryItems.map((it) => Container(
                            margin: const EdgeInsets.only(bottom: 8),
                            decoration: BoxDecoration(
                              color: it.isShortfall ? const Color(0xFFFFF3E0) : (it.isComplete ? const Color(0xFFEAF8EF) : cs.surface),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(color: it.isShortfall ? const Color(0xFFF59E0B) : (it.isComplete ? const Color(0xFF10B981) : cs.outlineVariant)),
                            ),
                            child: InkWell(
                              borderRadius: BorderRadius.circular(12),
                              onTap: _scanRequired ? (it.isComplete ? null : _openScanner) : () => _confirmManual(only: it),
                              child: Padding(
                                padding: const EdgeInsets.all(12),
                                child: Row(
                                  children: [
                                    Icon(
                                      it.isShortfall ? Icons.warning_amber_rounded : (it.isComplete ? Icons.check_circle_rounded : (_scanRequired ? Icons.qr_code_scanner_rounded : Icons.edit_note_rounded)),
                                      color: it.isShortfall ? const Color(0xFFB45309) : (it.isComplete ? const Color(0xFF10B981) : cs.primary),
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text(skuName(it.productSku, it.productName), style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                                          const SizedBox(height: 2),
                                          Text('SKU ${it.productSku}${(it.barcode ?? '').isNotEmpty ? ' · Código ${it.barcode}' : ''} · Cant. ${it.deliveredQty}/${it.quantity}',
                                              style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
                                          if (it.isShortfall && (it.noEntregaReason ?? '').isNotEmpty)
                                            Padding(
                                              padding: const EdgeInsets.only(top: 3),
                                              child: Text('Motivo: ${it.noEntregaReason}',
                                                  style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: Color(0xFFB45309))),
                                            ),
                                          if (!_scanRequired)
                                            for (final b in _packagesOf(it))
                                              Padding(
                                                padding: const EdgeInsets.only(top: 3),
                                                child: Text('📦 Va empacado en el bulto ${b.number}${b.lines.length > 1 ? ' junto con ${b.lines.where((l) => l.itemId != it.id).map((l) => l.sku).toSet().join(', ')}' : ''}',
                                                    style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: Color(0xFF2563EB))),
                                              ),
                                        ],
                                      ),
                                    ),
                                    if (!it.isComplete || !_scanRequired)
                                      Icon(Icons.chevron_right_rounded, color: cs.onSurfaceVariant),
                                  ],
                                ),
                              ),
                            ),
                          )),
                      const SizedBox(height: 16),
                      const Text('Punto de referencia', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                      const SizedBox(height: 6),
                      TextField(
                        controller: _referenceCtrl,
                        maxLines: 2,
                        decoration: const InputDecoration(
                          hintText: 'Ej: Casa azul con rejas negras, frente a la panadería...',
                          border: OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 16),
                      const Text('Firma del cliente', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                      const SizedBox(height: 6),
                      TextField(
                        controller: _receivedByCtrl,
                        textCapitalization: TextCapitalization.words,
                        decoration: const InputDecoration(
                          hintText: 'Nombre de quien recibe (opcional)',
                          prefixIcon: Icon(Icons.person_outline_rounded),
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                      const SizedBox(height: 8),
                      if (_signature != null) ...[
                        Container(
                          height: 120,
                          width: double.infinity,
                          decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12), border: Border.all(color: const Color(0xFF10B981), width: 1.5)),
                          child: Image.memory(_signature!, fit: BoxFit.contain),
                        ),
                        TextButton.icon(onPressed: _sign, icon: const Icon(Icons.refresh_rounded, size: 16), label: const Text('Repetir firma')),
                      ] else
                        InkWell(
                          onTap: _sign,
                          borderRadius: BorderRadius.circular(12),
                          child: Container(
                            height: 100,
                            width: double.infinity,
                            decoration: BoxDecoration(
                              color: cs.surfaceContainerHighest.withAlpha(100),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(color: cs.outlineVariant),
                            ),
                            child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                              Icon(Icons.draw_outlined, size: 30, color: cs.primary),
                              const SizedBox(height: 4),
                              Text('Toca para que el cliente firme', style: TextStyle(color: cs.onSurfaceVariant)),
                            ]),
                          ),
                        ),
                      const SizedBox(height: 16),
                      const Text('Foto de la entrega', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                      const SizedBox(height: 8),
                      if (_photoBytes != null)
                        ClipRRect(
                          borderRadius: BorderRadius.circular(12),
                          child: Image.memory(_photoBytes!, height: 180, width: double.infinity, fit: BoxFit.cover),
                        )
                      else
                        InkWell(
                          onTap: _takePhoto,
                          child: Container(
                            height: 140,
                            decoration: BoxDecoration(
                              color: cs.surfaceContainerHighest.withAlpha(100),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(color: cs.outlineVariant),
                            ),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(Icons.camera_alt_outlined, size: 32, color: cs.onSurfaceVariant),
                                const SizedBox(height: 6),
                                Text('Tomar foto', style: TextStyle(color: cs.onSurfaceVariant)),
                              ],
                            ),
                          ),
                        ),
                      if (_photoBytes != null) ...[
                        const SizedBox(height: 8),
                        TextButton.icon(
                          onPressed: _takePhoto,
                          icon: const Icon(Icons.refresh_rounded, size: 16),
                          label: const Text('Repetir foto'),
                        ),
                      ],
                      const SizedBox(height: 16),
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton.icon(
                          onPressed: _busy ? null : _markDelivered,
                          icon: _busy
                              ? const SizedBox(height: 16, width: 16, child: CircularProgressIndicator(strokeWidth: 2))
                              : const Icon(Icons.check_circle_outline),
                          label: const Text('Marcar entregado'),
                          style: FilledButton.styleFrom(backgroundColor: const Color(0xFF10B981)),
                        ),
                      ),
                    ] else if (_status == 'entregado') ...[
                      Row(
                        children: const [
                          Icon(Icons.check_circle_rounded, color: Color(0xFF10B981)),
                          SizedBox(width: 8),
                          Text('Pedido entregado', style: TextStyle(fontWeight: FontWeight.w700)),
                        ],
                      ),
                      if (((_deliveredOverride?['reference'] as String?) ?? (_delivery.deliveryReference as String?))?.isNotEmpty == true) ...[
                        const SizedBox(height: 10),
                        Text('Referencia: ${(_deliveredOverride?['reference'] as String?) ?? _delivery.deliveryReference}'),
                      ],
                      if (((_deliveredOverride?['photo'] as String?) ?? (_delivery.deliveryPhotoUrl as String?))?.isNotEmpty == true) ...[
                        const SizedBox(height: 10),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(12),
                          child: _deliveryPhoto((_deliveredOverride?['photo'] as String?) ?? _delivery.deliveryPhotoUrl as String),
                        ),
                      ],
                    ],
                  ],
                  ),
                ),
    );
  }
}
