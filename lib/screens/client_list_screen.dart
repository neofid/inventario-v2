import '../utils/rif_search.dart';
import 'dart:typed_data';
import '../utils/clients_export.dart';
import '../utils/document_email.dart';
import '../utils/file_download.dart';
import 'package:intl/intl.dart';
import 'package:printing/printing.dart';
import '../providers/currency_provider.dart';
import '../utils/clients_pdf.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../providers/inventory_provider.dart';
import '../services/supabase_service.dart';
import '../utils/notification_helper.dart';
import '../models/client.dart';
import '../models/zone.dart';
import '../widgets/client_filters.dart';
import '../widgets/pager_bar.dart';
import 'add_edit_client_screen.dart';

class ClientListScreen extends StatefulWidget {
  const ClientListScreen({super.key});

  @override
  State<ClientListScreen> createState() => _ClientListScreenState();
}

class _ClientListScreenState extends State<ClientListScreen> {
  Map<int, String> _sellerNames = {};
  ClientFilters _filters = const ClientFilters();
  int _pageSize = PagerBar.initialSize(10); // en celular abre en 5
  int _page = 0;
  final _search = TextEditingController();
  // Clientes con historial: a esos solo se les ofrece activar/desactivar.
  Set<int> _withMovement = {};

  Future<void> _loadMovement() async {
    try {
      final s = await SupabaseService.getClientIdsWithMovement();
      if (mounted) setState(() => _withMovement = s);
    } catch (_) {}
  }
  List<Zone> _zones = [];
  // La ficha se abre en esta misma pantalla (sin tapar la barra lateral).
  bool _formOpen = false;
  Client? _formClient;

  void _openForm([Client? c]) => setState(() {
        _formClient = c;
        _formOpen = true;
      });

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Provider.of<InventoryProvider>(context, listen: false).refreshClients();
    });
    _loadMovement();
    SupabaseService.getZones().then((l) {
      if (mounted) setState(() => _zones = l);
    });
    SupabaseService.getSellers().then((l) {
      if (mounted) setState(() => _sellerNames = {for (final x in l) if (x.id != null) x.id!: x.name});
    });
  }

  Future<void> _setActive(Client c, bool active) async {
    final provider = Provider.of<InventoryProvider>(context, listen: false);
    final ok = await provider.updateClient(c.copyWith(active: active));
    if (!mounted) return;
    NotificationHelper.showInfo(context,
        message: ok ? (active ? '${c.name} activado' : '${c.name} desactivado') : 'No se pudo actualizar el cliente');
  }

  /// Sin movimiento: se puede eliminar. Con movimiento (ventas, cuentas por
  /// cobrar, pedidos…): solo desactivar, para conservar el historial.
  Future<void> _deleteOrDeactivate(Client client) async {
    final provider = Provider.of<InventoryProvider>(context, listen: false);
    final cs = Theme.of(context).colorScheme;
    int n;
    try {
      n = await SupabaseService.clientMovementCount(client.id!);
    } catch (_) {
      n = 1; // ante la duda, no se elimina
    }
    if (!mounted) return;
    if (n > 0) {
      if (!client.active) {
        await showDialog<void>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('No se puede eliminar'),
            content: Text('${client.name} tiene historial ($n movimientos) y ya está desactivado.'),
            actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Entendido'))],
          ),
        );
        return;
      }
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('No se puede eliminar'),
          content: Text('${client.name} ya tiene movimiento ($n entre ventas, cuentas por cobrar, pedidos, '
              'cotizaciones o devoluciones), por eso no se puede eliminar.\n\n'
              'Puedes desactivarlo: deja de aparecer al vender o hacer pedidos y su historial se conserva.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Desactivar cliente')),
          ],
        ),
      );
      if (ok == true) await _setActive(client, false);
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Eliminar cliente'),
        content: Text('¿Eliminar a ${client.name}? No tiene movimientos.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: cs.error),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Eliminar'),
          ),
        ],
      ),
    );
    if (ok == true && mounted) {
      final done = await provider.deleteClient(client.id!);
      _loadMovement();
      if (mounted) {
        NotificationHelper.showInfo(context, message: done ? '${client.name} eliminado' : 'No se pudo eliminar el cliente');
      }
    }
  }

  // ---- Escritorio: una fila por cliente, a lo ancho (se ven muchos sin scrollear)
  static const _flex = [6, 2, 2, 2, 6, 2];
  static final _createdFmt = DateFormat('dd/MM/yyyy');

  Widget _wideHeader(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final style = TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: cs.onSurfaceVariant);
    Widget h(int i, String t) => Expanded(flex: _flex[i], child: Text(t, style: style));
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
      child: Row(children: [h(0, 'CLIENTE'), h(1, 'ZONA'), h(2, 'VENDEDOR'), h(3, 'TELÉFONO'), h(4, 'DIRECCIÓN'), h(5, 'CREADO'), const SizedBox(width: 104)]),
    );
  }

  Widget _wideRow(BuildContext context, Client client, InventoryProvider provider) {
    final cs = Theme.of(context).colorScheme;
    final muted = TextStyle(fontSize: 13, color: cs.onSurfaceVariant);
    final zone = _zones.where((z) => z.id == client.zoneId).firstOrNull?.name;
    Widget cell(int i, String? t) => Expanded(
          flex: _flex[i],
          child: Padding(
            padding: const EdgeInsets.only(right: 12),
            child: Text((t == null || t.isEmpty) ? '—' : t, style: muted, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
        );
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 3),
      decoration: BoxDecoration(
        color: Theme.of(context).cardColor,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: client.isPending ? Colors.amber.shade700 : cs.outlineVariant.withAlpha(90)),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => _openForm(client),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
          child: Row(
            children: [
              Expanded(
                flex: _flex[0],
                child: Padding(
                  padding: const EdgeInsets.only(right: 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (!client.active)
                        Container(
                          margin: const EdgeInsets.only(bottom: 2),
                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
                          decoration: BoxDecoration(color: Colors.grey.withAlpha(70), borderRadius: BorderRadius.circular(6)),
                          child: const Text('INACTIVO', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w800, color: Color(0xFF444444))),
                        ),
                      if (client.isPending || client.hasPendingChanges)
                        Container(
                          margin: const EdgeInsets.only(bottom: 2),
                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
                          decoration: BoxDecoration(
                            color: (client.isPending ? Colors.amber : Colors.orange).withAlpha(60),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(client.isPending ? 'POR APROBAR' : 'CAMPOS POR APROBAR',
                              style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w800, color: Color(0xFF92400E))),
                        ),
                      Text(client.name,
                          maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
                      if ((client.rif ?? '').isNotEmpty)
                        Row(children: [
                          Text('RIF: ${client.rif}', style: TextStyle(fontSize: 12, color: cs.primary.withAlpha(190))),
                          if ((client.rifDocUrl ?? '').isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(left: 6),
                              child: Tooltip(message: 'Tiene el RIF adjunto', child: Icon(Icons.attach_file_rounded, size: 14, color: cs.primary)),
                            ),
                        ]),
                    ],
                  ),
                ),
              ),
              cell(1, zone),
              cell(2, _sellerNames[client.sellerId]),
              cell(3, client.phone),
              cell(4, client.address),
              cell(5, client.createdAt == null ? null : _createdFmt.format(client.createdAt!.toLocal())),
              SizedBox(
                width: 104,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    PopupMenuButton<void>(
                      tooltip: 'Más opciones',
                      icon: Icon(Icons.more_vert_rounded, size: 19, color: cs.outline),
                      itemBuilder: (_) => [
                        PopupMenuItem(
                          onTap: () => _setActive(client, !client.active),
                          child: Row(children: [
                            Icon(client.active ? Icons.visibility_off_outlined : Icons.visibility_outlined,
                                size: 18, color: client.active ? Colors.orange.shade800 : const Color(0xFF10B981)),
                            const SizedBox(width: 10),
                            Text(client.active ? 'Desactivar cliente' : 'Activar cliente'),
                          ]),
                        ),
                      ],
                    ),
                    if (!_withMovement.contains(client.id))
                      IconButton(
                        tooltip: 'Eliminar cliente (no tiene movimiento)',
                        visualDensity: VisualDensity.compact,
                        icon: Icon(Icons.delete_outline_rounded, size: 19, color: cs.error),
                        onPressed: () => _deleteOrDeactivate(client),
                      ),
                    Icon(Icons.chevron_right_rounded, color: cs.outlineVariant),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// El aviso de "por aprobar" funciona como enlace: muestra solo esos clientes.
  bool _onlyPending = false;

  /// Clientes que cumplen la búsqueda y los filtros (lo que se ve en la lista y lo que se imprime).
  List<Client> _filteredClients(List<Client> all) {
    if (_onlyPending && all.any((c) => c.isPending || c.hasPendingChanges)) {
      all = all.where((c) => c.isPending || c.hasPendingChanges).toList();
    }
    // Filtros y orden; los creados por un vendedor (por aprobar) van primero.
    final q = _search.text.trim().toLowerCase();
    final searched = q.isEmpty
        ? all
        : all
            .where((c) =>
                textMatches(c.name, q) ||
                rifMatches(c.rif, q) ||
                (c.phone ?? '').toLowerCase().contains(q) ||
                (c.address ?? '').toLowerCase().contains(q) ||
                (c.contactName ?? '').toLowerCase().contains(q))
            .toList();
    // con el aviso de "por aprobar" encendido solo cuentan esos clientes: no se les aplican los filtros (un cliente nuevo aún está inactivo y el filtro "Activos" lo ocultaba)
    if (_onlyPending && all.any((c) => c.isPending || c.hasPendingChanges)) {
      return [...searched]..sort((a, b) => (a.isPending ? 0 : 1).compareTo(b.isPending ? 0 : 1));
    }
    return _filters.apply<Client>(
      searched,
      zone: (c) => c.zoneId,
      seller: (c) => c.sellerId,
      created: (c) => c.createdAt,
      name: (c) => c.name,
      rank: (c) => c.isPending ? 0 : (c.hasPendingChanges ? 1 : 2),
      isActive: (c) => c.active || c.isPending, // el cliente nuevo por aprobar todavía no está activo, pero debe verse
    );
  }

  /// Clientes a imprimir/exportar (los que cumplen la búsqueda y los filtros, no solo la página visible)
  /// y el resumen de filtros aplicados. Null si no hay ninguno.
  ({List<Client> list, String filters})? _outputData() {
    final provider = Provider.of<InventoryProvider>(context, listen: false);
    final list = _filteredClients(provider.clients);
    if (list.isEmpty) {
      NotificationHelper.showInfo(context, message: 'No hay clientes con esos filtros');
      return null;
    }
    final fmt = DateFormat('dd/MM/yyyy');
    final parts = <String>[
      if (_search.text.trim().isNotEmpty) 'búsqueda "${_search.text.trim()}"',
      if (_filters.zoneId != null) 'zona ${_zones.where((z) => z.id == _filters.zoneId).map((z) => z.name).firstOrNull ?? ''}',
      if (_filters.sellerId != null) 'vendedor ${_sellerNames[_filters.sellerId] ?? ''}',
      'estado ${switch (_filters.status) {
        ClientActive.activos => 'activos',
        ClientActive.inactivos => 'inactivos',
        ClientActive.todos => 'todos',
      }}',
      if (_filters.from != null) 'creados desde ${fmt.format(_filters.from!)}',
      if (_filters.to != null) 'creados hasta ${fmt.format(_filters.to!)}',
    ];
    return (list: list, filters: parts.join(' · '));
  }

  Map<int, String> get _zoneNames => {for (final z in _zones) z.id: z.name};

  Future<Uint8List> _pdfBytes(List<Client> list, String filters) {
    final cp = Provider.of<CurrencyProvider>(context, listen: false);
    return buildClientsPdf(
      clients: list,
      zoneNames: _zoneNames,
      sellerNames: _sellerNames,
      company: cp.companyName,
      rif: cp.companyRif,
      logoUrl: cp.companyLogoUrl,
      filtersSummary: filters,
    );
  }

  Future<void> _printClients() async {
    final d = _outputData();
    if (d == null) return;
    try {
      final bytes = await _pdfBytes(d.list, d.filters);
      await Printing.layoutPdf(name: 'clientes.pdf', onLayout: (_) async => bytes);
    } catch (e) {
      if (mounted) NotificationHelper.showInfo(context, message: 'No se pudo preparar la impresión: $e');
    }
  }

  /// Descarga el listado como PDF, Excel o CSV.
  Future<void> _exportClients(String kind) async {
    final d = _outputData();
    if (d == null) return;
    final stamp = DateFormat('yyyyMMdd_HHmm').format(DateTime.now());
    try {
      switch (kind) {
        case 'pdf':
          await saveBytes(await _pdfBytes(d.list, d.filters), 'clientes_$stamp.pdf', 'application/pdf');
        case 'xlsx':
          final bytes = clientsXlsxBytes(d.list, _zoneNames, _sellerNames, filters: d.filters);
          if (bytes != null) {
            await saveBytes(bytes, 'clientes_$stamp.xlsx', 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet');
          }
        case 'csv':
          await saveBytes(clientsCsvBytes(d.list, _zoneNames, _sellerNames), 'clientes_$stamp.csv', 'text/csv');
      }
    } catch (e) {
      if (mounted) NotificationHelper.showInfo(context, message: 'No se pudo exportar: $e');
    }
  }

  /// Envía el listado en PDF por correo (al propio o al de otra persona).
  Future<void> _emailClients() async {
    final d = _outputData();
    if (d == null) return;
    final pdf = _pdfBytes(d.list, d.filters)..ignore(); // se va armando mientras se escribe el correo
    await showEmailPdf(
      context,
      docTitle: 'Listado de clientes',
      pdf: pdf,
      filename: 'clientes.pdf',
      summary: [
        ['Clientes', '${d.list.length}'],
        if (d.filters.isNotEmpty) ['Filtros', d.filters],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    if (_formOpen) {
      return AddEditClientScreen(
        key: ValueKey(_formClient?.id ?? 'nuevo'),
        client: _formClient,
        embedded: true,
        onClose: () => setState(() => _formOpen = false),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('Clientes'),
        actions: [
          // barra unificada: imprimir, exportar y enviar por correo el listado con los filtros aplicados
          Tooltip(message: 'Imprimir', child: IconButton(onPressed: _printClients, icon: const Icon(Icons.print_rounded))),
          PopupMenuButton<String>(
            tooltip: 'Exportar',
            icon: const Icon(Icons.download_rounded),
            onSelected: _exportClients,
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'pdf', child: ListTile(leading: Icon(Icons.picture_as_pdf_outlined), title: Text('PDF'), dense: true, contentPadding: EdgeInsets.zero)),
              PopupMenuItem(value: 'xlsx', child: ListTile(leading: Icon(Icons.table_chart_outlined), title: Text('Excel (.xlsx)'), dense: true, contentPadding: EdgeInsets.zero)),
              PopupMenuItem(value: 'csv', child: ListTile(leading: Icon(Icons.description_outlined), title: Text('CSV'), dense: true, contentPadding: EdgeInsets.zero)),
            ],
          ),
          Tooltip(message: 'Enviar por correo', child: IconButton(onPressed: _emailClients, icon: const Icon(Icons.mail_outline_rounded))),
          const SizedBox(width: 4),
        ],
      ),
      body: Consumer<InventoryProvider>(
        builder: (context, provider, child) {
          final wide = MediaQuery.of(context).size.width >= 1000;
          // Filtros y orden; los creados por un vendedor (por aprobar) van primero.
          final filtered = _filteredClients(provider.clients);

          // Buscador y filtros: fijos arriba, siempre visibles (también sin clientes).
          final maxW = wide ? 2000.0 : 800.0;
          final pendingNew = provider.clients.where((c) => c.isPending).length;
          final pendingChanges = provider.clients.where((c) => !c.isPending && c.hasPendingChanges).length;
          Widget withHeader(Widget body) => Column(
                children: [
                  if (pendingNew > 0 || pendingChanges > 0)
                    Center(
                      child: ConstrainedBox(
                        constraints: BoxConstraints(maxWidth: maxW),
                        child: InkWell(
                         borderRadius: BorderRadius.circular(12),
                         onTap: () => setState(() {
                           _onlyPending = !_onlyPending;
                           _page = 0;
                         }),
                         child: Container(
                          width: double.infinity,
                          margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                          decoration: BoxDecoration(color: Colors.amber.withAlpha(45), borderRadius: BorderRadius.circular(12), border: Border.all(color: Colors.amber.shade700)),
                          child: Row(children: [
                            Icon(Icons.how_to_reg_outlined, color: Colors.amber.shade900),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                [
                                  if (pendingNew > 0) '$pendingNew ${pendingNew == 1 ? 'cliente nuevo por aprobar' : 'clientes nuevos por aprobar'}',
                                  if (pendingChanges > 0) '$pendingChanges con cambios por aprobar',
                                ].join(' · '),
                                style: const TextStyle(fontWeight: FontWeight.w700, color: Color(0xFF92400E), decoration: TextDecoration.underline),
                              ),
                            ),
                            Text(_onlyPending ? 'Ver todos' : 'Ver', style: const TextStyle(fontWeight: FontWeight.w700, color: Color(0xFF92400E))),
                            Icon(_onlyPending ? Icons.close_rounded : Icons.chevron_right_rounded, color: Colors.amber.shade900, size: 20),
                          ]),
                         ),
                        ),
                      ),
                    ),
                  Center(
                    child: ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: maxW),
                      child: Column(
                        children: [
                          ClientFilterBar(
                            search: TextField(
                              controller: _search,
                              onChanged: (_) => setState(() => _page = 0),
                              decoration: InputDecoration(
                                labelText: 'Buscar',
                                hintText: 'Nombre, RIF, teléfono o dirección',
                                prefixIcon: const Icon(Icons.search_rounded),
                                isDense: true,
                                suffixIcon: _search.text.isEmpty
                                    ? null
                                    : IconButton(
                                        icon: const Icon(Icons.close_rounded, size: 18),
                                        onPressed: () => setState(() => _search.clear()),
                                      ),
                              ),
                            ),
                            showStatus: true,
                            zones: _zones,
                            sellers: [for (final e in _sellerNames.entries) (id: e.key, name: e.value)],
                            filters: _filters,
                            onChanged: (f) => setState(() {
                              _filters = f;
                              _page = 0;
                            }),
                            shown: filtered.length,
                            total: provider.clients.length,
                          ),
                        ],
                      ),
                    ),
                  ),
                  Expanded(child: body),
                ],
              );
          if (provider.clients.isEmpty) {
            return withHeader(RefreshIndicator(
              onRefresh: () => provider.loadProducts(),
              child: ListView(
                children: [
                  const SizedBox(height: 120),
                  Center(
                    child: Column(
                      children: [
                        Builder(builder: (context) {
                          final isDark = Theme.of(context).brightness == Brightness.dark;
                          return Container(
                            padding: const EdgeInsets.all(24),
                            decoration: BoxDecoration(
                              color: isDark
                                  ? colorScheme.surfaceVariant
                                  : colorScheme.tertiaryContainer.withAlpha(100),
                              shape: BoxShape.circle,
                            ),
                            child: Icon(Icons.people_outline_rounded,
                                size: 48, color: colorScheme.tertiary),
                          );
                        }),
                        const SizedBox(height: 20),
                        Text(
                          'Sin clientes',
                          style: Theme.of(context)
                              .textTheme
                              .titleLarge
                              ?.copyWith(fontWeight: FontWeight.bold),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          'Agrega clientes para asociarlos a tus ventas.',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: colorScheme.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ));
          }

          final page = PagerBar.clampPage(_page, filtered.length, _pageSize);
          final paged = filtered.skip(page * _pageSize).take(_pageSize).toList();
          return withHeader(Column(children: [
            Expanded(child: RefreshIndicator(
            onRefresh: () => provider.loadProducts(),
            child: Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxW),
              child: ListView.builder(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            itemCount: paged.length + (wide ? 1 : 0) + (filtered.isEmpty ? 1 : 0),
            itemBuilder: (context, index) {
              if (wide && index == 0) return _wideHeader(context);
              if (filtered.isEmpty) {
                return const Padding(
                  padding: EdgeInsets.all(32),
                  child: Center(child: Text('Ningún cliente coincide con los filtros.')),
                );
              }
              final client = paged[index - (wide ? 1 : 0)];
              if (wide) return _wideRow(context, client, provider);
              return Dismissible(
                key: ValueKey(client.id),
                direction: _withMovement.contains(client.id) ? DismissDirection.none : DismissDirection.endToStart,
                // Con movimiento no se elimina: se ofrece desactivar (lo gestiona el diálogo).
                confirmDismiss: (direction) async {
                  await _deleteOrDeactivate(client);
                  return false;
                },
                background: Container(
                  margin: const EdgeInsets.symmetric(vertical: 5),
                  decoration: BoxDecoration(
                    color: colorScheme.error,
                    borderRadius: BorderRadius.circular(18),
                  ),
                  alignment: Alignment.centerRight,
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  child: const Icon(Icons.delete_outline_rounded,
                      color: Colors.white, size: 28),
                ),
                child: Card(
                  margin: const EdgeInsets.symmetric(vertical: 5),
                  child: InkWell(
                    onTap: () => _openForm(client),
                    borderRadius: BorderRadius.circular(18),
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Row(
                        children: [
                          Container(
                            width: 48,
                            height: 48,
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                colors: [
                                  const Color(0xFF26A69A),
                                  const Color(0xFF26A69A).withAlpha(180),
                                ],
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                              ),
                              borderRadius: BorderRadius.circular(14),
                            ),
                            child: Center(
                              child: Text(
                                client.name.isNotEmpty
                                    ? client.name.substring(0, 1).toUpperCase()
                                    : '?',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 20,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                if (!client.active)
                                  Container(
                                    margin: const EdgeInsets.only(bottom: 4),
                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                    decoration: BoxDecoration(color: Colors.grey.withAlpha(70), borderRadius: BorderRadius.circular(6)),
                                    child: const Text('INACTIVO',
                                        style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, color: Color(0xFF444444))),
                                  ),
                                if (client.hasPendingChanges)
                                  Container(
                                    margin: const EdgeInsets.only(bottom: 4),
                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                    decoration: BoxDecoration(
                                      color: Colors.orange.withAlpha(50),
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: const Text('TIENE CAMPOS POR APROBAR · pedidos del vendedor',
                                        style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, color: Color(0xFF9A3412))),
                                  ),
                                if (client.isPending)
                                  Container(
                                    margin: const EdgeInsets.only(bottom: 4),
                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                    decoration: BoxDecoration(
                                      color: Colors.amber.withAlpha(60),
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: const Text('POR APROBAR · creado por un vendedor',
                                        style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, color: Color(0xFF92400E))),
                                  ),
                                Text(
                                  client.name,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 15,
                                  ),
                                ),
                                if (client.contactName != null &&
                                    client.contactName!.isNotEmpty) ...[
                                  const SizedBox(height: 3),
                                  Text(
                                    client.contactName!,
                                    style: TextStyle(
                                      color: colorScheme.onSurfaceVariant,
                                      fontSize: 13,
                                    ),
                                  ),
                                ],
                                if (client.rif != null &&
                                    client.rif!.isNotEmpty) ...[
                                  const SizedBox(height: 2),
                                  Row(
                                    children: [
                                      Icon(Icons.fingerprint_rounded,
                                          size: 13,
                                          color: colorScheme.primary.withAlpha(180)),
                                      const SizedBox(width: 4),
                                      Text(
                                        'RIF: ${client.rif!}',
                                        style: TextStyle(
                                          color: colorScheme.primary.withAlpha(180),
                                          fontSize: 12,
                                          fontWeight: FontWeight.w500,
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                                if (client.zoneId != null) ...[
                                  const SizedBox(height: 2),
                                  Row(
                                    children: [
                                      Icon(Icons.map_outlined, size: 13, color: colorScheme.onSurfaceVariant),
                                      const SizedBox(width: 4),
                                      Text(
                                        'Zona: ${_zones.where((z) => z.id == client.zoneId).firstOrNull?.name ?? '—'}',
                                        style: TextStyle(color: colorScheme.onSurfaceVariant, fontSize: 12),
                                      ),
                                    ],
                                  ),
                                ],
                                if (client.sellerId != null) ...[
                                  const SizedBox(height: 2),
                                  Row(
                                    children: [
                                      Icon(Icons.badge_outlined, size: 13, color: colorScheme.onSurfaceVariant),
                                      const SizedBox(width: 4),
                                      Text(
                                        'Vendedor: ${(_sellerNames[client.sellerId] ?? '—')}',
                                        style: TextStyle(color: colorScheme.onSurfaceVariant, fontSize: 12),
                                      ),
                                    ],
                                  ),
                                ],
                                if (client.phone != null &&
                                    client.phone!.isNotEmpty) ...[
                                  const SizedBox(height: 2),
                                  Row(
                                    children: [
                                      Icon(Icons.phone_outlined,
                                          size: 13,
                                          color: colorScheme.onSurfaceVariant),
                                      const SizedBox(width: 4),
                                      Text(
                                        client.phone!,
                                        style: TextStyle(
                                          color: colorScheme.onSurfaceVariant,
                                          fontSize: 12,
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                                if (client.address != null &&
                                    client.address!.isNotEmpty) ...[
                                  const SizedBox(height: 2),
                                  Row(
                                    children: [
                                      Icon(Icons.location_on_outlined,
                                          size: 13,
                                          color: colorScheme.onSurfaceVariant),
                                      const SizedBox(width: 4),
                                      Expanded(
                                        child: Text(
                                          client.address!,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            color: colorScheme.onSurfaceVariant,
                                            fontSize: 12,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ],
                            ),
                          ),
                          PopupMenuButton<void>(
                            tooltip: 'Más opciones',
                            icon: Icon(Icons.more_vert_rounded, size: 20, color: colorScheme.outline),
                            itemBuilder: (_) => [
                              PopupMenuItem(
                                onTap: () => _setActive(client, !client.active),
                                child: Row(children: [
                                  Icon(client.active ? Icons.visibility_off_outlined : Icons.visibility_outlined,
                                      size: 18, color: client.active ? Colors.orange.shade800 : const Color(0xFF10B981)),
                                  const SizedBox(width: 10),
                                  Text(client.active ? 'Desactivar cliente' : 'Activar cliente'),
                                ]),
                              ),
                            ],
                          ),
                          Icon(Icons.chevron_right_rounded,
                              color: colorScheme.outlineVariant),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            },
              ),
            ),
          ))),
            PagerBar(
              total: filtered.length,
              pageSize: _pageSize,
              page: page,
              itemsLabel: 'Clientes',
              endInset: MediaQuery.of(context).size.width < 700 ? 150 : 0,
              onPageSizeChanged: (v) => setState(() {
                _pageSize = v;
                _page = 0;
              }),
              onPageChanged: (p) => setState(() => _page = p),
            ),
          ]));
        },
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _openForm(),
        icon: const Icon(Icons.add_rounded),
        label: const Text('Nuevo'),
      ),
    );
  }
}
