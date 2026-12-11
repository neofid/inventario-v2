import 'package:flutter/material.dart';
import '../models/role_product.dart' show RoleClient;
import '../services/supabase_service.dart';

/// Reglas de crédito de la empresa (globales): cuándo un cliente queda
/// bloqueado para que se le apruebe un pedido a crédito, y qué roles pueden
/// autorizar una excepción. Solo las edita el administrador.
class CreditRulesSection extends StatefulWidget {
  const CreditRulesSection({super.key});

  @override
  State<CreditRulesSection> createState() => _CreditRulesSectionState();
}

class _CreditRulesSectionState extends State<CreditRulesSection> {
  final _maxCtrl = TextEditingController();
  bool _overdue = true;
  bool _overLimit = true;
  bool _oldBlock = false;
  final _oldDaysCtrl = TextEditingController(text: '50');
  String _oldBasis = 'emision';
  Set<String> _roles = {'oficina'};
  Map<String, String> _roleLabels = {
    'oficina': 'Oficina',
    'almacen': 'Almacén',
    'despachador': 'Despachador',
    'vendedor': 'Vendedor',
  };
  bool _loading = true;
  bool _saving = false;
  String? _error;

  // Clientes sin restricciones de crédito (socios): exentos de todas las reglas de arriba.
  List<({int id, String name, String? rif})> _unrestricted = [];
  List<RoleClient> _allClients = [];
  int? _removingId;
  final _addCtrl = TextEditingController();
  String _addQuery = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _maxCtrl.dispose();
    _oldDaysCtrl.dispose();
    _addCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final (r, templates, unrestricted, clients) = await (
        SupabaseService.getCreditRules(),
        SupabaseService.adminGetRoleTemplates(),
        SupabaseService.getUnrestrictedCreditClients(),
        SupabaseService.getRoleClients(),
      ).wait;
      if (!mounted) return;
      setState(() {
        if (r != null) {
          _maxCtrl.text = r.maxOpenInvoices?.toString() ?? '';
          _overdue = r.blockOnOverdue;
          _overLimit = r.blockOverLimit;
          _roles = r.overrideRoles.where((x) => x != 'admin').toSet();
          _oldBlock = r.oldInvoiceBlock;
          _oldDaysCtrl.text = '${r.oldInvoiceDays}';
          _oldBasis = r.oldInvoiceBasis;
        }
        for (final t in templates.where((t) => t.custom)) {
          _roleLabels[t.role] = t.label ?? 'Rol';
        }
        _unrestricted = unrestricted;
        _allClients = clients.where((c) => !c.isPending && c.active).toList();
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  Future<void> _addUnrestricted(RoleClient c) async {
    if (_unrestricted.any((u) => u.id == c.id)) return;
    setState(() {
      _unrestricted = [..._unrestricted, (id: c.id, name: c.name, rif: c.rif)];
      _addCtrl.clear();
      _addQuery = '';
    });
    try {
      await SupabaseService.setClientCreditUnrestricted(c.id, true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _unrestricted = _unrestricted.where((u) => u.id != c.id).toList());
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('No se pudo agregar: $e')));
    }
  }

  Future<void> _removeUnrestricted(int id) async {
    final prev = _unrestricted;
    setState(() {
      _removingId = id;
      _unrestricted = _unrestricted.where((u) => u.id != id).toList();
    });
    try {
      await SupabaseService.setClientCreditUnrestricted(id, false);
    } catch (e) {
      if (!mounted) return;
      setState(() => _unrestricted = prev);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('No se pudo quitar: $e')));
    } finally {
      if (mounted) setState(() => _removingId = null);
    }
  }

  Future<void> _save() async {
    final max = _maxCtrl.text.trim().isEmpty ? null : int.tryParse(_maxCtrl.text.trim());
    if (_maxCtrl.text.trim().isNotEmpty && (max == null || max < 1)) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('El máximo de pedidos debe ser un número mayor que 0 (o déjalo vacío).')));
      return;
    }
    final oldDays = int.tryParse(_oldDaysCtrl.text.trim());
    if (oldDays == null || oldDays < 1) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Los días de la regla de facturas antiguas deben ser un número mayor que 0.')));
      return;
    }
    setState(() => _saving = true);
    try {
      await SupabaseService.setCreditRules(
          maxOpenInvoices: max, blockOnOverdue: _overdue, blockOverLimit: _overLimit, overrideRoles: _roles.toList(),
          oldInvoiceBlock: _oldBlock, oldInvoiceDays: oldDays, oldInvoiceBasis: _oldBasis);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Reglas de crédito guardadas.')));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('No se pudo guardar: $e')));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()));
    if (_error != null) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: Column(children: [
          Text('No se pudieron cargar las reglas.\n$_error', textAlign: TextAlign.center),
          const SizedBox(height: 8),
          OutlinedButton(onPressed: _load, child: const Text('Reintentar')),
        ]),
      );
    }
    final cs = Theme.of(context).colorScheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Un cliente queda bloqueado para que se le apruebe un pedido a crédito cuando se cumple alguna de estas reglas. '
              'Los pedidos de contado nunca se bloquean.',
              style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant),
            ),
            const SizedBox(height: 14),
            SizedBox(
              width: 320,
              child: TextField(
                controller: _maxCtrl,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: 'Máximo de pedidos pendientes',
                  helperText: 'Con ese número de pedidos pendientes (cualquiera, vencidos o no) ya no se aprueban más pedidos a crédito. Vacío = sin tope.',
                  helperMaxLines: 3,
                  prefixIcon: Icon(Icons.receipt_long_outlined),
                ),
              ),
            ),
            const SizedBox(height: 6),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: _overdue,
              onChanged: (v) => setState(() => _overdue = v),
              title: const Text('Bloquear si tiene facturas vencidas'),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: _overLimit,
              onChanged: (v) => setState(() => _overLimit = v),
              title: const Text('Bloquear si el pedido supera el crédito disponible'),
              subtitle: const Text('Solo aplica a clientes que tienen un límite de crédito definido.'),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: _oldBlock,
              onChanged: (v) => setState(() => _oldBlock = v),
              title: const Text('Solo de contado si tiene una factura antigua'),
              subtitle: const Text('El cliente con una factura pendiente que ya cumplió los días elegidos no puede despacharse a crédito: solo de contado.'),
            ),
            if (_oldBlock) ...[
              const SizedBox(height: 4),
              Wrap(spacing: 16, runSpacing: 12, crossAxisAlignment: WrapCrossAlignment.center, children: [
                SizedBox(
                  width: 230,
                  child: TextField(
                    controller: _oldDaysCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: 'Días (o más)', suffixText: 'días', prefixIcon: Icon(Icons.timer_outlined)),
                  ),
                ),
                SegmentedButton<String>(
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(value: 'emision', label: Text('Desde la emisión')),
                    ButtonSegment(value: 'vencimiento', label: Text('Desde el vencimiento')),
                  ],
                  selected: {_oldBasis},
                  onSelectionChanged: (v) => setState(() => _oldBasis = v.first),
                ),
              ]),
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  _oldBasis == 'emision'
                      ? 'Cuenta los días desde la fecha en que se emitió la factura, aunque todavía no esté vencida.'
                      : 'Cuenta los días desde la fecha de vencimiento de la factura (los días que lleva vencida).',
                  style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
                ),
              ),
            ],
            const Divider(height: 28),
            const Text('¿Quién puede autorizar una excepción?', style: TextStyle(fontWeight: FontWeight.w700)),
            const SizedBox(height: 2),
            Text('Aprobar el pedido igual, dejando una nota. Queda registrado quién y por qué.', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
            const SizedBox(height: 6),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              value: true,
              onChanged: null,
              title: const Text('Administrador (siempre)'),
            ),
            for (final e in _roleLabels.entries)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                value: _roles.contains(e.key),
                onChanged: (v) => setState(() => v == true ? _roles.add(e.key) : _roles.remove(e.key)),
                title: Text(e.value),
              ),
            const SizedBox(height: 10),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton.icon(
                onPressed: _saving ? null : _save,
                icon: _saving
                    ? const SizedBox(height: 16, width: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.check_rounded, size: 18),
                label: const Text('Guardar reglas'),
              ),
            ),
            const Divider(height: 28),
            const Text('Clientes sin restricciones de crédito', style: TextStyle(fontWeight: FontWeight.w700)),
            const SizedBox(height: 2),
            Text(
              'Los que estén en esta lista nunca quedan bloqueados por ninguna de las reglas de arriba (límite de monto, facturas pendientes o vencidas, factura antigua), sin importar su crédito. Se agregan y se quitan al instante, sin tener que guardar.',
              style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
            ),
            const SizedBox(height: 10),
            if (_unrestricted.isEmpty)
              Text('Ningún cliente en esta lista.', style: TextStyle(fontSize: 12.5, fontStyle: FontStyle.italic, color: cs.onSurfaceVariant))
            else
              Wrap(spacing: 8, runSpacing: 8, children: [
                for (final u in _unrestricted)
                  InputChip(
                    label: Text(u.name),
                    avatar: _removingId == u.id ? const SizedBox(height: 14, width: 14, child: CircularProgressIndicator(strokeWidth: 2)) : null,
                    onDeleted: _removingId == u.id ? null : () => _removeUnrestricted(u.id),
                  ),
              ]),
            const SizedBox(height: 10),
            SizedBox(
              width: 360,
              child: TextField(
                controller: _addCtrl,
                onChanged: (v) => setState(() => _addQuery = v.trim()),
                decoration: InputDecoration(
                  labelText: 'Agregar cliente',
                  hintText: 'Buscar por nombre o RIF…',
                  prefixIcon: const Icon(Icons.person_add_alt_1_outlined),
                  suffixIcon: _addQuery.isEmpty
                      ? null
                      : IconButton(
                          icon: const Icon(Icons.clear_rounded, size: 18),
                          onPressed: () => setState(() {
                            _addCtrl.clear();
                            _addQuery = '';
                          }),
                        ),
                ),
              ),
            ),
            if (_addQuery.isNotEmpty) ...[
              const SizedBox(height: 6),
              Builder(builder: (context) {
                final q = _addQuery.toLowerCase();
                final matches = _allClients
                    .where((c) =>
                        !_unrestricted.any((u) => u.id == c.id) &&
                        (c.name.toLowerCase().contains(q) || (c.rif ?? '').toLowerCase().contains(q)))
                    .take(8)
                    .toList();
                if (matches.isEmpty) {
                  return Text('Ningún cliente coincide con "$_addQuery".', style: TextStyle(fontSize: 12.5, fontStyle: FontStyle.italic, color: cs.onSurfaceVariant));
                }
                return SizedBox(
                  width: 360,
                  child: Card(
                    margin: EdgeInsets.zero,
                    color: cs.surfaceContainerHighest,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final c in matches)
                          ListTile(
                            dense: true,
                            title: Text(c.name),
                            subtitle: c.rif == null ? null : Text(c.rif!),
                            onTap: () => _addUnrestricted(c),
                          ),
                      ],
                    ),
                  ),
                );
              }),
            ],
          ],
        ),
      ),
    );
  }
}
