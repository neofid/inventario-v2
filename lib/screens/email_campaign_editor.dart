import 'dart:async';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'emails_screen.dart';

/// Crear o editar una campaña comercial: catálogo, productos nuevos u oferta. Se guarda como borrador, se puede probar
/// en cualquier correo y se envía a la audiencia elegida (solo clientes con correo y que no se hayan dado de baja).
class EmailCampaignEditor extends StatefulWidget {
  final Map<String, dynamic>? campaign;
  final bool duplicate;
  const EmailCampaignEditor({super.key, this.campaign, this.duplicate = false});

  @override
  State<EmailCampaignEditor> createState() => _EmailCampaignEditorState();
}

class _EmailCampaignEditorState extends State<EmailCampaignEditor> {
  bool _loading = true;
  bool _busy = false;
  String? _error;
  int? _id;
  String _kind = 'catalogo';
  final _title = TextEditingController();
  final _subject = TextEditingController();
  final _message = TextEditingController();
  final _discount = TextEditingController();

  // filtros de productos
  int _days = 15;
  final Set<String> _categories = {};
  final Set<String> _marcas = {};
  final Set<int> _productIds = {};
  bool _onlyStock = true;
  int _limit = 12;
  DateTime? _validUntil;

  // audiencia
  String _mode = 'all';
  final Set<int> _zones = {};
  final Set<int> _sellers = {};
  final Set<int> _clients = {};
  Map<String, dynamic>? _preview;
  Timer? _debounce;

  Map<String, dynamic> _lk = {};
  List<String> get _allCategories => [for (final e in (_lk['categories'] as List? ?? const [])) '$e'];
  List<String> get _allMarcas => [for (final e in (_lk['marcas'] as List? ?? const [])) '$e'];
  List<Map<String, dynamic>> _list(String k) => [for (final e in (_lk[k] as List? ?? const [])) Map<String, dynamic>.from(e as Map)];

  @override
  void initState() {
    super.initState();
    _init();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    for (final c in [_title, _subject, _message, _discount]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _init() async {
    try {
      _lk = Map<String, dynamic>.from(await emailRpc('get_email_lookups') as Map);
      final c = widget.campaign;
      if (c != null) {
        _id = widget.duplicate ? null : (c['id'] as num).toInt();
        _kind = c['kind'] as String;
        _title.text = '${c['title']}${widget.duplicate ? ' (copia)' : ''}';
        _subject.text = c['subject'] as String? ?? '';
        _message.text = c['message'] as String? ?? '';
        final f = Map<String, dynamic>.from(c['filters'] as Map? ?? {});
        _days = (f['days'] as num?)?.toInt() ?? 15;
        _categories.addAll([for (final e in (f['categories'] as List? ?? const [])) '$e']);
        _marcas.addAll([for (final e in (f['marcas'] as List? ?? const [])) '$e']);
        _productIds.addAll([for (final e in (f['product_ids'] as List? ?? const [])) (e as num).toInt()]);
        _onlyStock = f['only_stock'] != false;
        _limit = (f['limit'] as num?)?.toInt() ?? 12;
        if (f['discount'] != null) _discount.text = '${f['discount']}';
        if (f['valid_until'] != null) _validUntil = DateTime.tryParse('${f['valid_until']}');
        final a = Map<String, dynamic>.from(c['audience'] as Map? ?? {});
        _mode = a['mode'] as String? ?? 'all';
        _zones.addAll([for (final e in (a['zones'] as List? ?? const [])) (e as num).toInt()]);
        _sellers.addAll([for (final e in (a['sellers'] as List? ?? const [])) (e as num).toInt()]);
        _clients.addAll([for (final e in (a['clients'] as List? ?? const [])) (e as num).toInt()]);
      }
      if (!mounted) return;
      setState(() => _loading = false);
      _refreshPreview();
    } catch (e) {
      if (mounted) setState(() {
            _loading = false;
            _error = emailErr(e);
          });
    }
  }

  Map<String, dynamic> get _filters => {
        'days': _days,
        'categories': _categories.toList(),
        'marcas': _marcas.toList(),
        'product_ids': _productIds.toList(),
        'only_stock': _onlyStock,
        'limit': _limit,
        if (_kind == 'oferta' && _discount.text.trim().isNotEmpty) 'discount': double.tryParse(_discount.text.trim().replaceAll(',', '.')) ?? 0,
        if (_kind == 'oferta' && _validUntil != null) 'valid_until': DateFormat('yyyy-MM-dd').format(_validUntil!),
      };

  Map<String, dynamic> get _audience => {'mode': _mode, 'zones': _zones.toList(), 'sellers': _sellers.toList(), 'clients': _clients.toList()};

  void _refreshPreview() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 400), () async {
      try {
        final r = Map<String, dynamic>.from(await emailRpc('email_audience_preview', {'p_audience': _audience}) as Map);
        if (mounted) setState(() => _preview = r);
      } catch (_) {}
    });
  }

  void _touch(VoidCallback f) {
    setState(f);
    _refreshPreview();
  }

  String? _validate() {
    if (_title.text.trim().isEmpty) return 'Escribe el título del correo';
    if (_subject.text.trim().isEmpty) return 'Escribe el asunto';
    if (_kind == 'oferta') {
      final d = double.tryParse(_discount.text.trim().replaceAll(',', '.'));
      if (d == null || d <= 0 || d >= 100) return 'Escribe el descuento en % (entre 1 y 99)';
      if (_categories.isEmpty && _marcas.isEmpty && _productIds.isEmpty) return 'Elige al menos una categoría, marca o producto en oferta';
    }
    if (_mode == 'clients' && _clients.isEmpty) return 'Elige al menos un cliente';
    return null;
  }

  Future<int?> _save() async {
    final err = _validate();
    if (err != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(err)));
      return null;
    }
    try {
      final id = await emailRpc('save_email_campaign', {
        'p_id': _id,
        'p_kind': _kind,
        'p_title': _title.text,
        'p_subject': _subject.text,
        'p_message': _message.text.trim().isEmpty ? null : _message.text.trim(),
        'p_filters': _filters,
        'p_audience': _audience,
      });
      _id = (id as num).toInt();
      return _id;
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(emailErr(e))));
      return null;
    }
  }

  Future<void> _saveDraft() async {
    setState(() => _busy = true);
    final id = await _save();
    if (!mounted) return;
    setState(() => _busy = false);
    if (id != null) Navigator.of(context).pop(true);
  }

  Future<void> _sendTest() async {
    final ctrl = TextEditingController(text: await lastTestEmail() ?? '');
    if (!mounted) return;
    final to = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Enviarme una prueba'),
        content: TextField(controller: ctrl, keyboardType: TextInputType.emailAddress, decoration: const InputDecoration(labelText: 'Correo donde recibir la prueba', border: OutlineInputBorder())),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text.trim()), child: const Text('Enviar prueba')),
        ],
      ),
    );
    if (to == null || to.isEmpty) return;
    if (!isValidEmail(to)) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Ese correo no es válido')));
      return;
    }
    await saveLastTestEmail(to);
    setState(() => _busy = true);
    final id = await _save();
    if (id == null) {
      if (mounted) setState(() => _busy = false);
      return;
    }
    try {
      final r = await Supabase.instance.client.functions.invoke('send-campaign-email', body: {'campaignId': id, 'testTo': to});
      final d = r.data as Map?;
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(d?['sent'] == true ? 'Prueba enviada a $to' : 'No se pudo enviar la prueba (${d?['reason'] ?? 'error'})')));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('No se pudo enviar la prueba: ${emailErr(e)}')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _send() async {
    final n = (_preview?['will_receive'] as num?)?.toInt() ?? 0;
    if (n == 0) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Ningún cliente de esta audiencia tiene correo para recibirlo')));
      return;
    }
    setState(() => _busy = true);
    final id = await _save();
    if (id == null) {
      if (mounted) setState(() => _busy = false);
      return;
    }
    if (!mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Enviar campaña'),
        content: Text('Se enviará "${_subject.text.trim()}" a $n cliente${n == 1 ? '' : 's'}. Después no se puede deshacer.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text('Enviar a $n')),
        ],
      ),
    );
    if (ok != true) {
      if (mounted) setState(() => _busy = false);
      return;
    }
    try {
      final r = await Supabase.instance.client.functions.invoke('send-campaign-email', body: {'campaignId': id});
      final d = Map<String, dynamic>.from(r.data as Map);
      if (!mounted) return;
      String msg;
      if (d['testMode'] == true) {
        msg = 'Modo prueba: no se envió a los clientes. Te llegó un correo de muestra y se habría enviado a ${d['wouldSend']} cliente(s).';
      } else if (d['sent'] == true) {
        msg = 'Enviado a ${d['ok']} cliente(s)${(d['failed'] ?? 0) > 0 ? ' (${d['failed']} con error)' : ''}.';
      } else {
        msg = switch (d['reason']) {
          'sin_destinatarios' => 'No hay clientes con correo en esta audiencia.',
          'sin_productos' => 'No hay productos que cumplan los filtros de esta campaña.',
          'ya_enviada' => 'Esta campaña ya fue enviada.',
          _ => 'No se pudo enviar (${d['reason'] ?? 'error'}).',
        };
      }
      await showDialog<void>(context: context, builder: (ctx) => AlertDialog(content: Text(msg), actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Entendido'))]));
      if (mounted && d['sent'] == true) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('No se pudo enviar: ${emailErr(e)}')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pickProducts() async {
    final all = _list('products');
    final sel = {..._productIds};
    final q = TextEditingController();
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setD) {
        final f = q.text.trim().toLowerCase();
        final shown = all.where((p) => f.isEmpty || '${p['name']} ${p['sku']}'.toLowerCase().contains(f)).take(80).toList();
        return AlertDialog(
          title: const Text('Productos en oferta'),
          content: SizedBox(
            width: 460,
            height: 420,
            child: Column(children: [
              TextField(controller: q, onChanged: (_) => setD(() {}), decoration: const InputDecoration(prefixIcon: Icon(Icons.search_rounded), hintText: 'Buscar producto o SKU', isDense: true)),
              Expanded(
                child: ListView(children: [
                  for (final p in shown)
                    CheckboxListTile(
                      dense: true,
                      value: sel.contains((p['id'] as num).toInt()),
                      title: Text('${p['name']}', style: const TextStyle(fontSize: 13)),
                      subtitle: Text('${p['sku']}', style: const TextStyle(fontSize: 11)),
                      onChanged: (v) => setD(() => v == true ? sel.add((p['id'] as num).toInt()) : sel.remove((p['id'] as num).toInt())),
                    ),
                ]),
              ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
            FilledButton(
              onPressed: () {
                setState(() {
                  _productIds
                    ..clear()
                    ..addAll(sel);
                });
                Navigator.pop(ctx);
              },
              child: Text('Listo (${sel.length})'),
            ),
          ],
        );
      }),
    );
  }

  Future<void> _pickClients() async {
    final all = _list('clients');
    final sel = {..._clients};
    final q = TextEditingController();
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setD) {
        final f = q.text.trim().toLowerCase();
        final shown = all.where((c) => f.isEmpty || '${c['name']} ${c['email']}'.toLowerCase().contains(f)).toList();
        return AlertDialog(
          title: const Text('Elegir clientes'),
          content: SizedBox(
            width: 460,
            height: 420,
            child: Column(children: [
              TextField(controller: q, onChanged: (_) => setD(() {}), decoration: const InputDecoration(prefixIcon: Icon(Icons.search_rounded), hintText: 'Buscar cliente', isDense: true)),
              Expanded(
                child: ListView(children: [
                  for (final c in shown)
                    CheckboxListTile(
                      dense: true,
                      value: sel.contains((c['id'] as num).toInt()),
                      title: Text('${c['name']}', style: const TextStyle(fontSize: 13)),
                      subtitle: Text(c['optout'] == true ? 'Se dio de baja' : ((c['email'] ?? '').toString().trim().isEmpty ? 'Sin correo' : '${c['email']}'), style: const TextStyle(fontSize: 11)),
                      onChanged: (v) => setD(() => v == true ? sel.add((c['id'] as num).toInt()) : sel.remove((c['id'] as num).toInt())),
                    ),
                ]),
              ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
            FilledButton(
              onPressed: () {
                _touch(() {
                  _clients
                    ..clear()
                    ..addAll(sel);
                });
                Navigator.pop(ctx);
              },
              child: Text('Listo (${sel.length})'),
            ),
          ],
        );
      }),
    );
  }

  Widget _section(String title, List<Widget> children) => Padding(
        padding: const EdgeInsets.only(bottom: 18),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(title, style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w800))),
          ...children,
        ]),
      );

  Widget _chips<T>(List<T> all, Set<T> sel, String Function(T) label, {VoidCallback? after}) => Wrap(spacing: 6, runSpacing: 2, children: [
        for (final x in all)
          FilterChip(
            label: Text(label(x)),
            selected: sel.contains(x),
            onSelected: (v) => setState(() {
              v ? sel.add(x) : sel.remove(x);
              after?.call();
            }),
          ),
      ]);

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: Text(_id == null ? 'Nueva campaña' : 'Editar campaña')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(child: Text(_error!, style: TextStyle(color: cs.error)))
              : Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 760),
                    child: ListView(padding: const EdgeInsets.all(16), children: [
                      _section('¿Qué quieres enviar?', [
                        SegmentedButton<String>(
                          segments: const [
                            ButtonSegment(value: 'catalogo', label: Text('Catálogo'), icon: Icon(Icons.menu_book_outlined)),
                            ButtonSegment(value: 'nuevos', label: Text('Nuevos'), icon: Icon(Icons.fiber_new_rounded)),
                            ButtonSegment(value: 'oferta', label: Text('Oferta'), icon: Icon(Icons.local_offer_outlined)),
                          ],
                          selected: {_kind},
                          onSelectionChanged: (v) => setState(() => _kind = v.first),
                        ),
                      ]),
                      _section('El correo', [
                        TextField(controller: _title, decoration: const InputDecoration(labelText: 'Título (se ve dentro del correo)', border: OutlineInputBorder(), isDense: true)),
                        const SizedBox(height: 10),
                        TextField(controller: _subject, decoration: const InputDecoration(labelText: 'Asunto', border: OutlineInputBorder(), isDense: true)),
                        const SizedBox(height: 10),
                        TextField(controller: _message, maxLines: 3, decoration: const InputDecoration(labelText: 'Mensaje (opcional)', border: OutlineInputBorder(), isDense: true)),
                      ]),
                      if (_kind == 'nuevos')
                        _section('Productos nuevos', [
                          Wrap(spacing: 6, children: [
                            for (final d in const [7, 15, 30, 60])
                              ChoiceChip(label: Text('Últimos $d días'), selected: _days == d, onSelected: (_) => setState(() => _days = d)),
                          ]),
                          const SizedBox(height: 8),
                          Text('Limitar a estas categorías (si no eliges, van todas)', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                          _chips<String>(_allCategories, _categories, (x) => x),
                          const SizedBox(height: 6),
                          Text('Marcas', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                          _chips<String>(_allMarcas, _marcas, (x) => x),
                        ]),
                      if (_kind == 'oferta')
                        _section('Oferta', [
                          Row(children: [
                            SizedBox(width: 140, child: TextField(controller: _discount, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'Descuento', suffixText: '%', border: OutlineInputBorder(), isDense: true))),
                            const SizedBox(width: 12),
                            OutlinedButton.icon(
                              onPressed: () async {
                                final now = DateTime.now();
                                final d = await showDatePicker(context: context, initialDate: _validUntil ?? now.add(const Duration(days: 7)), firstDate: now, lastDate: now.add(const Duration(days: 365)));
                                if (d != null) setState(() => _validUntil = d);
                              },
                              icon: const Icon(Icons.event_rounded, size: 18),
                              label: Text(_validUntil == null ? 'Válida hasta…' : 'Hasta ${DateFormat('dd/MM/yyyy').format(_validUntil!)}'),
                            ),
                            if (_validUntil != null) IconButton(onPressed: () => setState(() => _validUntil = null), icon: const Icon(Icons.close_rounded, size: 18)),
                          ]),
                          const SizedBox(height: 10),
                          Text('¿Qué productos entran en la oferta? (elige categorías, marcas y/o productos)', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                          _chips<String>(_allCategories, _categories, (x) => x),
                          const SizedBox(height: 6),
                          _chips<String>(_allMarcas, _marcas, (x) => x),
                          const SizedBox(height: 6),
                          OutlinedButton.icon(onPressed: _pickProducts, icon: const Icon(Icons.add_rounded, size: 18), label: Text(_productIds.isEmpty ? 'Elegir productos concretos' : '${_productIds.length} producto(s) elegido(s)')),
                        ]),
                      if (_kind != 'catalogo')
                        _section('Opciones de productos', [
                          SwitchListTile(contentPadding: EdgeInsets.zero, dense: true, value: _onlyStock, onChanged: (v) => setState(() => _onlyStock = v), title: const Text('Solo productos con existencia')),
                          Row(children: [
                            const Text('Máximo de productos en el correo: '),
                            DropdownButton<int>(value: _limit, items: [for (final n in const [6, 12, 20, 40]) DropdownMenuItem(value: n, child: Text('$n'))], onChanged: (v) => setState(() => _limit = v ?? 12)),
                          ]),
                        ]),
                      _section('¿A quién se envía?', [
                        SegmentedButton<String>(
                          segments: const [
                            ButtonSegment(value: 'all', label: Text('Todos')),
                            ButtonSegment(value: 'filter', label: Text('Por zona o vendedor')),
                            ButtonSegment(value: 'clients', label: Text('Elegir clientes')),
                          ],
                          selected: {_mode},
                          onSelectionChanged: (v) => _touch(() => _mode = v.first),
                        ),
                        if (_mode == 'filter') ...[
                          const SizedBox(height: 8),
                          Text('Zonas (si no eliges, todas)', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                          Wrap(spacing: 6, children: [
                            for (final z in _list('zones'))
                              FilterChip(
                                label: Text('${z['name']}'),
                                selected: _zones.contains((z['id'] as num).toInt()),
                                onSelected: (v) => _touch(() => v ? _zones.add((z['id'] as num).toInt()) : _zones.remove((z['id'] as num).toInt())),
                              ),
                          ]),
                          const SizedBox(height: 6),
                          Text('Vendedores (si no eliges, todos)', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                          Wrap(spacing: 6, children: [
                            for (final v0 in _list('sellers'))
                              FilterChip(
                                label: Text('${v0['name']}'),
                                selected: _sellers.contains((v0['id'] as num).toInt()),
                                onSelected: (v) => _touch(() => v ? _sellers.add((v0['id'] as num).toInt()) : _sellers.remove((v0['id'] as num).toInt())),
                              ),
                          ]),
                        ],
                        if (_mode == 'clients') ...[
                          const SizedBox(height: 8),
                          OutlinedButton.icon(onPressed: _pickClients, icon: const Icon(Icons.people_alt_outlined, size: 18), label: Text(_clients.isEmpty ? 'Elegir clientes' : '${_clients.length} cliente(s) elegido(s)')),
                        ],
                        const SizedBox(height: 10),
                        if (_preview != null)
                          Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(color: cs.surfaceContainerHighest.withAlpha(90), borderRadius: BorderRadius.circular(10)),
                            child: Text(
                              '${_preview!['will_receive']} cliente(s) recibirán este correo.'
                              '${(_preview!['optout'] ?? 0) > 0 ? ' ${_preview!['optout']} se dieron de baja.' : ''}'
                              ' De ${_preview!['clients_total']} clientes, solo los que tienen correo registrado pueden recibirlo.',
                              style: const TextStyle(fontSize: 12.5),
                            ),
                          ),
                      ]),
                      Wrap(spacing: 10, runSpacing: 8, children: [
                        OutlinedButton(onPressed: _busy ? null : _saveDraft, child: const Text('Guardar borrador')),
                        OutlinedButton.icon(onPressed: _busy ? null : _sendTest, icon: const Icon(Icons.mark_email_unread_outlined, size: 18), label: const Text('Enviarme una prueba')),
                        FilledButton.icon(onPressed: _busy ? null : _send, icon: _busy ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.send_rounded, size: 18), label: const Text('Enviar')),
                      ]),
                      const SizedBox(height: 30),
                    ]),
                  ),
                ),
    );
  }
}
