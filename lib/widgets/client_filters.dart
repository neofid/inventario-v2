import 'collapsible_header.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../models/zone.dart';

enum ClientSort { nameAsc, nameDesc, newest, oldest }

enum ClientActive { activos, inactivos, todos }

extension on ClientSort {
  String get label => switch (this) {
        ClientSort.nameAsc => 'Nombre A → Z',
        ClientSort.nameDesc => 'Nombre Z → A',
        ClientSort.newest => 'Más recientes',
        ClientSort.oldest => 'Más antiguos',
      };
}

/// Filtros y orden de la lista de clientes (zona, vendedor, fecha de
/// creación, alfabético). Los "por aprobar" siempre van primero.
class ClientFilters {
  final int? zoneId;
  final int? sellerId;
  final DateTime? from;
  final DateTime? to;
  final ClientSort sort;
  final ClientActive status;

  const ClientFilters({this.zoneId, this.sellerId, this.from, this.to, this.sort = ClientSort.nameAsc, this.status = ClientActive.activos});

  bool get active => zoneId != null || sellerId != null || from != null || to != null || status != ClientActive.activos;

  ClientFilters copyWith({
    int? zoneId,
    int? sellerId,
    DateTime? from,
    DateTime? to,
    ClientSort? sort,
    ClientActive? status,
    bool clearZone = false,
    bool clearSeller = false,
    bool clearDates = false,
    bool clearFrom = false,
    bool clearTo = false,
  }) =>
      ClientFilters(
        zoneId: clearZone ? null : (zoneId ?? this.zoneId),
        sellerId: clearSeller ? null : (sellerId ?? this.sellerId),
        from: (clearDates || clearFrom) ? null : (from ?? this.from),
        to: (clearDates || clearTo) ? null : (to ?? this.to),
        sort: sort ?? this.sort,
        status: status ?? this.status,
      );

  /// Filtra y ordena [items]. [rank] (menor = primero) mantiene arriba los
  /// clientes por aprobar o con cambios por aprobar.
  List<T> apply<T>(
    List<T> items, {
    required int? Function(T) zone,
    required int? Function(T) seller,
    required DateTime? Function(T) created,
    required String Function(T) name,
    int Function(T)? rank,
    bool Function(T)? isActive,
  }) {
    final out = items.where((c) {
      if (isActive != null) {
        final a = isActive(c);
        if (status == ClientActive.activos && !a) return false;
        if (status == ClientActive.inactivos && a) return false;
      }
      if (zoneId != null && zone(c) != zoneId) return false;
      if (sellerId != null && seller(c) != sellerId) return false;
      final d = created(c);
      if (from != null && (d == null || d.toLocal().isBefore(DateTime(from!.year, from!.month, from!.day)))) return false;
      if (to != null && (d == null || d.toLocal().isAfter(DateTime(to!.year, to!.month, to!.day, 23, 59, 59)))) return false;
      return true;
    }).toList();
    out.sort((a, b) {
      if (rank != null) {
        final r = rank(a).compareTo(rank(b));
        if (r != 0) return r;
      }
      final na = name(a).toLowerCase(), nb = name(b).toLowerCase();
      final da = created(a), db = created(b);
      switch (sort) {
        case ClientSort.nameAsc:
          return na.compareTo(nb);
        case ClientSort.nameDesc:
          return nb.compareTo(na);
        case ClientSort.newest:
          return (db ?? DateTime(1970)).compareTo(da ?? DateTime(1970));
        case ClientSort.oldest:
          return (da ?? DateTime(1970)).compareTo(db ?? DateTime(1970));
      }
    });
    return out;
  }
}

class ClientFilterBar extends StatelessWidget {
  final List<Zone> zones;
  final List<({int id, String name})>? sellers; // null: no se ofrece filtro por vendedor
  final ClientFilters filters;
  final ValueChanged<ClientFilters> onChanged;
  final int shown;
  final int total;
  final bool showStatus;

  /// En celular se ocultan "Creado desde/hasta" (ocupaban demasiado espacio).
  final bool hideDatesOnMobile;

  /// Buscador (se dibuja a la izquierda de los filtros; en pantallas angostas, arriba).
  final Widget? search;

  const ClientFilterBar({
    this.showStatus = false,
    this.hideDatesOnMobile = false,
    this.search,
    super.key,
    required this.zones,
    required this.sellers,
    required this.filters,
    required this.onChanged,
    required this.shown,
    required this.total,
  });

  static final _fmt = DateFormat('dd/MM/yyyy');

  Widget _drop<T>({
    required String label,
    required T? value,
    required List<DropdownMenuItem<T?>> items,
    required ValueChanged<T?> onChanged,
    double width = 225,
  }) =>
      SizedBox(
        width: width,
        child: DropdownButtonFormField<T?>(
          value: value,
          isExpanded: true,
          isDense: true,
          decoration: InputDecoration(labelText: label, isDense: true, border: const OutlineInputBorder()),
          items: items,
          onChanged: onChanged,
        ),
      );

  /// Resumen de lo elegido, para mostrarlo como botones que se quitan con un toque.
  List<(String, ClientFilters)> _activeChips() => [
        if (filters.zoneId != null) ('Zona: ${zones.where((z) => z.id == filters.zoneId).map((z) => z.name).firstOrNull ?? '—'}', filters.copyWith(clearZone: true)),
        if (sellers != null && filters.sellerId != null) ('Vendedor: ${sellers!.where((v) => v.id == filters.sellerId).map((v) => v.name).firstOrNull ?? '—'}', filters.copyWith(clearSeller: true)),
        if (showStatus && filters.status != ClientActive.activos) ('Estado: ${filters.status == ClientActive.inactivos ? 'Inactivos' : 'Todos'}', filters.copyWith(status: ClientActive.activos)),
        if (filters.from != null && filters.to != null) ('Creado: ${_fmt.format(filters.from!)} – ${_fmt.format(filters.to!)}', filters.copyWith(clearDates: true)),
        if (filters.from != null && filters.to == null) ('Creado desde ${_fmt.format(filters.from!)}', filters.copyWith(clearFrom: true)),
        if (filters.to != null && filters.from == null) ('Creado hasta ${_fmt.format(filters.to!)}', filters.copyWith(clearTo: true)),
      ];

  /// Celular: buscador, una sola línea con Filtros y Ordenar, y debajo lo que está filtrado; todos los filtros en una hoja inferior.
  Widget _mobile(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final chips = _activeChips();
    final n = chips.length;
    final statusText = !showStatus
        ? ''
        : switch (filters.status) {
            ClientActive.activos => 'Activos · ',
            ClientActive.inactivos => 'Inactivos · ',
            _ => 'Todos · ',
          };
    return CollapsibleHeader(
      summary: '$statusText$shown de $total clientes',
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (search != null) search!,
            if (search != null) const SizedBox(height: 10),
            Row(children: [
              OutlinedButton.icon(
                onPressed: () => _openSheet(context),
                style: OutlinedButton.styleFrom(
                  shape: const StadiumBorder(),
                  visualDensity: VisualDensity.compact,
                  side: BorderSide(color: n > 0 ? cs.primary : cs.outlineVariant),
                  backgroundColor: n > 0 ? cs.primaryContainer.withAlpha(120) : null,
                ),
                icon: const Icon(Icons.tune_rounded, size: 18),
                label: Text(n > 0 ? 'Filtros ($n)' : 'Filtros'),
              ),
              const SizedBox(width: 8),
              PopupMenuButton<ClientSort>(
                tooltip: 'Ordenar',
                onSelected: (v) => onChanged(filters.copyWith(sort: v)),
                itemBuilder: (_) => [for (final o in ClientSort.values) CheckedPopupMenuItem(value: o, checked: filters.sort == o, child: Text(o.label))],
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                  decoration: BoxDecoration(border: Border.all(color: cs.outlineVariant), borderRadius: BorderRadius.circular(24)),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    const Icon(Icons.swap_vert_rounded, size: 18),
                    const SizedBox(width: 6),
                    Text(filters.sort.label, style: const TextStyle(fontSize: 13)),
                  ]),
                ),
              ),
              const Spacer(),
              Text('$shown de $total', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant, fontWeight: FontWeight.w600)),
            ]),
            if (chips.isNotEmpty) ...[
              const SizedBox(height: 8),
              Wrap(spacing: 6, runSpacing: 0, children: [
                for (final c in chips)
                  InputChip(
                    label: Text(c.$1, style: const TextStyle(fontSize: 12)),
                    visualDensity: VisualDensity.compact,
                    onDeleted: () => onChanged(c.$2),
                  ),
                if (filters.active)
                  ActionChip(
                    avatar: const Icon(Icons.filter_alt_off_outlined, size: 16),
                    label: const Text('Limpiar', style: TextStyle(fontSize: 12)),
                    visualDensity: VisualDensity.compact,
                    onPressed: () => onChanged(ClientFilters(sort: filters.sort)),
                  ),
              ]),
            ],
          ],
        ),
      ),
    );
  }

  /// Hoja con todos los filtros: se aplican al elegirlos.
  Future<void> _openSheet(BuildContext context) {
    var f = filters;
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.9, maxWidth: 640),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => StatefulBuilder(builder: (ctx, setSheet) {
        void change(ClientFilters nf) {
          setSheet(() => f = nf);
          onChanged(nf);
        }

        final bottom = MediaQuery.of(ctx).viewInsets.bottom;
        return SafeArea(
          child: Padding(
            padding: EdgeInsets.fromLTRB(20, 0, 20, 16 + bottom),
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  const Expanded(child: Text('Filtros', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800))),
                  if (f.active) TextButton(onPressed: () => change(ClientFilters(sort: f.sort)), child: const Text('Limpiar')),
                ]),
                const SizedBox(height: 8),
                _drop<int>(
                  label: 'Zona',
                  value: zones.any((z) => z.id == f.zoneId) ? f.zoneId : null,
                  width: double.infinity,
                  items: [
                    const DropdownMenuItem<int?>(value: null, child: Text('Todas')),
                    ...zones.map((z) => DropdownMenuItem<int?>(value: z.id, child: Text(z.name, overflow: TextOverflow.ellipsis))),
                  ],
                  onChanged: (v) => change(v == null ? f.copyWith(clearZone: true) : f.copyWith(zoneId: v)),
                ),
                if (sellers != null) ...[
                  const SizedBox(height: 12),
                  _drop<int>(
                    label: 'Vendedor',
                    value: sellers!.any((v) => v.id == f.sellerId) ? f.sellerId : null,
                    width: double.infinity,
                    items: [
                      const DropdownMenuItem<int?>(value: null, child: Text('Todos')),
                      ...sellers!.map((v) => DropdownMenuItem<int?>(value: v.id, child: Text(v.name, overflow: TextOverflow.ellipsis))),
                    ],
                    onChanged: (v) => change(v == null ? f.copyWith(clearSeller: true) : f.copyWith(sellerId: v)),
                  ),
                ],
                if (showStatus) ...[
                  const SizedBox(height: 14),
                  const Text('Estado', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 6),
                  Wrap(spacing: 8, children: [
                    for (final o in const [(ClientActive.activos, 'Activos'), (ClientActive.inactivos, 'Inactivos'), (ClientActive.todos, 'Todos')])
                      ChoiceChip(label: Text(o.$2), selected: f.status == o.$1, onSelected: (_) => change(f.copyWith(status: o.$1))),
                  ]),
                ],
                const SizedBox(height: 14),
                const Text('Fecha de creación', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
                const SizedBox(height: 8),
                _DateRangeButton(
                  from: f.from,
                  to: f.to,
                  width: double.infinity,
                  onRange: (from, to) => change(f.copyWith(from: from, to: to, clearFrom: from == null, clearTo: to == null)),
                ),
                const SizedBox(height: 18),
                SizedBox(width: double.infinity, child: FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('Listo'))),
              ]),
            ),
          ),
        );
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    // celular: diseño compacto (buscador, Filtros y Ordenar en una línea; los filtros en una hoja)
    if (MediaQuery.of(context).size.width < 700) return _mobile(context);
    final cs = Theme.of(context).colorScheme;
    final controls = <Widget>[
      _drop<int>(
        label: 'Zona',
        value: zones.any((z) => z.id == filters.zoneId) ? filters.zoneId : null,
        width: 170,
        items: [
          const DropdownMenuItem<int?>(value: null, child: Text('Todas')),
          ...zones.map((z) => DropdownMenuItem<int?>(value: z.id, child: Text(z.name, overflow: TextOverflow.ellipsis))),
        ],
        onChanged: (v) => onChanged(v == null ? filters.copyWith(clearZone: true) : filters.copyWith(zoneId: v)),
      ),
      if (sellers != null)
        _drop<int>(
          label: 'Vendedor',
          value: sellers!.any((s) => s.id == filters.sellerId) ? filters.sellerId : null,
          width: 170,
          items: [
            const DropdownMenuItem<int?>(value: null, child: Text('Todos')),
            ...sellers!.map((s) => DropdownMenuItem<int?>(value: s.id, child: Text(s.name, overflow: TextOverflow.ellipsis))),
          ],
          onChanged: (v) => onChanged(v == null ? filters.copyWith(clearSeller: true) : filters.copyWith(sellerId: v)),
        ),
      if (showStatus)
        _drop<ClientActive>(
          label: 'Estado',
          value: filters.status,
          width: 135,
          items: const [
            DropdownMenuItem<ClientActive?>(value: ClientActive.activos, child: Text('Activos')),
            DropdownMenuItem<ClientActive?>(value: ClientActive.inactivos, child: Text('Inactivos')),
            DropdownMenuItem<ClientActive?>(value: ClientActive.todos, child: Text('Todos')),
          ],
          onChanged: (v) => onChanged(filters.copyWith(status: v ?? ClientActive.activos)),
        ),
      if (!(hideDatesOnMobile && MediaQuery.of(context).size.width < 700))
        _DateRangeButton(
          from: filters.from,
          to: filters.to,
          onRange: (from, to) => onChanged(filters.copyWith(from: from, to: to, clearFrom: from == null, clearTo: to == null)),
        ),
      _drop<ClientSort>(
        label: 'Ordenar',
        value: filters.sort,
        width: 165,
        items: [for (final s in ClientSort.values) DropdownMenuItem<ClientSort?>(value: s, child: Text(s.label))],
        onChanged: (v) => onChanged(filters.copyWith(sort: v ?? ClientSort.nameAsc)),
      ),
    ];

    final summary = filters.active
        ? Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Row(
              children: [
                Text('$shown de $total clientes', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant, fontWeight: FontWeight.w600)),
                const SizedBox(width: 8),
                TextButton.icon(
                  onPressed: () => onChanged(ClientFilters(sort: filters.sort)), // vuelve a Activos
                  icon: const Icon(Icons.filter_alt_off_outlined, size: 16),
                  label: const Text('Limpiar filtros'),
                  style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                ),
              ],
            ),
          )
        : const SizedBox.shrink();

    final statusText = !showStatus
        ? ''
        : switch (filters.status) {
            ClientActive.activos => 'Activos · ',
            ClientActive.inactivos => 'Inactivos · ',
            _ => 'Todos · ',
          };
    return CollapsibleHeader(
        summary: '$statusText$shown de $total clientes',
        child: LayoutBuilder(builder: (context, c) {
      // Ancho suficiente: buscador y filtros en una sola línea, alineados.
      final oneLine = search != null && c.maxWidth >= 1280;
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (oneLine)
              Row(
                children: [
                  Expanded(child: search!),
                  for (final w in controls) ...[const SizedBox(width: 10), w],
                ],
              )
            else ...[
              if (search != null) search!,
              if (search != null) const SizedBox(height: 10),
              Wrap(spacing: 10, runSpacing: 10, crossAxisAlignment: WrapCrossAlignment.center, children: controls),
            ],
            summary,
          ],
        ),
      );
    }));
  }
}

/// Fecha de creación: un solo botón que abre un selector de RANGO (desde/hasta a la vez),
/// en vez de dos cajas separadas para "desde" y "hasta".
class _DateRangeButton extends StatelessWidget {
  final DateTime? from;
  final DateTime? to;
  final void Function(DateTime? from, DateTime? to) onRange;
  final double width;
  const _DateRangeButton({required this.from, required this.to, required this.onRange, this.width = 230});

  static final _fmt = DateFormat('dd/MM/yyyy');

  Future<void> _pick(BuildContext context) async {
    final now = DateTime.now();
    final r = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: DateTime(now.year + 1, 12, 31),
      initialDateRange: (from != null && to != null) ? DateTimeRange(start: from!, end: to!) : null,
      helpText: 'Fecha de creación',
    );
    if (r != null) onRange(r.start, r.end);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final has = from != null || to != null;
    final label = !has
        ? 'Fecha de creación'
        : from != null && to != null
            ? '${_fmt.format(from!)} – ${_fmt.format(to!)}'
            : from != null
                ? 'Desde ${_fmt.format(from!)}'
                : 'Hasta ${_fmt.format(to!)}';
    return SizedBox(
      width: width,
      height: 48, // misma altura que FilterSelectBox (Vendedor, Estado): para que todos los campos queden alineados
      child: Row(mainAxisSize: width == double.infinity ? MainAxisSize.max : MainAxisSize.min, children: [
        Expanded(
          child: OutlinedButton.icon(
            onPressed: () => _pick(context),
            style: OutlinedButton.styleFrom(
              alignment: Alignment.centerLeft,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              foregroundColor: has ? cs.primary : cs.onSurfaceVariant,
              side: BorderSide(color: has ? cs.primary : cs.outlineVariant),
            ),
            icon: const Icon(Icons.calendar_month_outlined, size: 18),
            label: Text(label, style: const TextStyle(fontSize: 12.5), overflow: TextOverflow.ellipsis),
          ),
        ),
        if (has)
          IconButton(
            tooltip: 'Quitar fecha de creación',
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.close_rounded, size: 16),
            onPressed: () => onRange(null, null),
          ),
      ]),
    );
  }
}
