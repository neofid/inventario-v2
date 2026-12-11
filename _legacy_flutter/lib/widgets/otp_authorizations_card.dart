import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../services/supabase_service.dart';

String _err(Object e) => (e is PostgrestException ? e.message : '$e').replaceFirst(RegExp(r'^Exception: '), '');

/// Un criterio que pide autorización con código OTP al correo de otra persona.
class _Criterion {
  final String key;
  final String title;
  final String what; // qué pide el código, en una frase
  final IconData icon;
  const _Criterion(this.key, this.title, this.what, this.icon);
}

const _criteria = [
  _Criterion('cambio', 'Traspasos entre cuentas', 'Cada traspaso entre Caja y Bancos necesita el código de uno de los autorizadores.', Icons.swap_horiz_rounded),
  _Criterion('void', 'Anular pagos y abonos', 'Cada anulación de un pago o abono necesita el código de uno de los autorizadores.', Icons.undo_rounded),
  _Criterion('pedido_credito', 'Facturar de contado a un cliente con restricción de crédito',
      'A un cliente con restricción (demasiadas facturas pendientes, vencidas o con muchos días desde su emisión) no se le factura a crédito. De contado sí, pero el pedido solo pasa a Almacén con el código de uno de los autorizadores. Apagado, no se pide código.',
      Icons.credit_score_outlined),
  _Criterion('devolucion', 'Devoluciones',
      'Cualquier cuenta con acceso a Devoluciones puede pedirla, pero solo se registra con el código de uno de los autorizadores. Los administradores no necesitan código.',
      Icons.assignment_return_outlined),
  _Criterion('precio', 'Cambiar la lista de precios de facturación',
      'Facturar con una lista distinta de Mayor 1 (Mayor 2, Gran mayor o PDV) solo se permite con el código de uno de los autorizadores.',
      Icons.sell_outlined),
  _Criterion('descuento', 'Descuentos de Oficina en pedidos',
      'Oficina puede aplicar un descuento a un pedido, pero solo queda aplicado con el código de uno de los autorizadores. Un administrador lo aplica directo, sin código.',
      Icons.percent_rounded),
];

/// Configuración > Seguridad > "Autorizaciones con código OTP": por cada criterio, si pide código y quiénes lo autorizan.
/// Solo la ve el administrador (el servidor responde "no autorizado" a cualquier otro).
class OtpAuthorizationsCard extends StatefulWidget {
  const OtpAuthorizationsCard({super.key});

  @override
  State<OtpAuthorizationsCard> createState() => _OtpAuthorizationsCardState();
}

class _OtpAuthorizationsCardState extends State<OtpAuthorizationsCard> {
  Map<String, ({bool require, List<String> approvers})>? _config; // null: no es administrador o aún no carga
  Map<String, String> _names = {};
  bool _push = false;
  int _ttl = 3;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final c = await SupabaseService.adminGetOtpConfig();
    if (c == null) return;
    Map<String, String> names = {};
    try {
      final me = SupabaseService.currentUserId;
      if (me != null) names[me] = '${await SupabaseService.currentUserLabel()} (tú)';
      for (final u in await SupabaseService.adminListStaff()) {
        names['${u['account_id']}'] = '${u['display_name'] ?? ''}';
      }
    } catch (_) {}
    if (mounted) {
      setState(() {
        _config = c;
        _names = names;
        _push = SupabaseService.lastOtpPush;
        _ttl = SupabaseService.lastOtpTtl;
      });
    }
  }

  Future<void> _edit(_Criterion k) async {
    final cur = _config![k.key]!;
    final ok = await showDialog<bool>(context: context, builder: (_) => _RuleDialog(criterion: k, require: cur.require, approvers: cur.approvers.toSet()));
    if (ok == true) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final cfg = _config;
    if (cfg == null) return const SizedBox.shrink();
    final cs = Theme.of(context).colorScheme;
    return Card(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
          child: Row(children: [
            Icon(Icons.verified_user_outlined, color: cs.primary, size: 22),
            const SizedBox(width: 10),
            const Expanded(child: Text('Autorizaciones con código OTP', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15))),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
          child: Text('Cada criterio tiene su interruptor y sus propios autorizadores: reciben el código por correo y se lo dan a quien lo pide (vence en el tiempo que elijas abajo). Nadie puede autorizar lo suyo.',
              style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
        ),
        for (final k in _criteria) ...[
          const Divider(height: 1),
          ListTile(
            leading: Icon(k.icon, color: cs.primary),
            title: Text(k.title, style: const TextStyle(fontWeight: FontWeight.w700)),
            subtitle: Text(
              !cfg[k.key]!.require
                  ? 'Sin código (desactivado)'
                  : cfg[k.key]!.approvers.isEmpty
                      ? 'Sin autorizadores: no se pide código'
                      : 'Autorizan: ${cfg[k.key]!.approvers.map((id) => _names[id] ?? 'Usuario').join(', ')}',
              style: TextStyle(fontSize: 12.5, color: !cfg[k.key]!.require || cfg[k.key]!.approvers.isEmpty ? cs.error : cs.onSurfaceVariant),
            ),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () => _edit(k),
          ),
        ],
        const Divider(height: 1),
        ListTile(
          leading: Icon(Icons.timer_outlined, color: cs.primary),
          title: const Text('Vencimiento del código', style: TextStyle(fontWeight: FontWeight.w700)),
          subtitle: const Text('Minutos que tiene quien autoriza para dar el código antes de que venza y haya que pedir uno nuevo.', style: TextStyle(fontSize: 12.5)),
          trailing: DropdownButton<int>(
            value: const [1, 2, 3, 5, 10, 15, 30].contains(_ttl) ? _ttl : 3,
            underline: const SizedBox.shrink(),
            items: [for (final m in const [1, 2, 3, 5, 10, 15, 30]) DropdownMenuItem(value: m, child: Text('$m min'))],
            onChanged: (v) async {
              if (v == null) return;
              final prev = _ttl;
              setState(() => _ttl = v);
              try {
                await SupabaseService.adminSetOtpTtl(v);
              } catch (e) {
                if (mounted) setState(() => _ttl = prev);
              }
            },
          ),
        ),
        const Divider(height: 1),
        SwitchListTile(
          secondary: Icon(Icons.notifications_active_outlined, color: cs.primary),
          title: const Text('Avisar también por notificación push', style: TextStyle(fontWeight: FontWeight.w700)),
          subtitle: const Text('Además del correo, quien autoriza recibe un aviso en el teléfono o el navegador (sin el código: el código solo va por correo).', style: TextStyle(fontSize: 12.5)),
          value: _push,
          onChanged: (v) async {
            setState(() => _push = v);
            try {
              await SupabaseService.adminSetOtpPush(v);
            } catch (e) {
              if (mounted) setState(() => _push = !v);
            }
          },
        ),
      ]),
    );
  }
}

class _RuleDialog extends StatefulWidget {
  final _Criterion criterion;
  final bool require;
  final Set<String> approvers;
  const _RuleDialog({required this.criterion, required this.require, required this.approvers});

  @override
  State<_RuleDialog> createState() => _RuleDialogState();
}

class _RuleDialogState extends State<_RuleDialog> {
  List<({String id, String name, String email})> _people = const [];
  late final Set<String> _sel = {...widget.approvers};
  late bool _require = widget.require;
  bool _loading = true;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final staff = await SupabaseService.adminListStaff();
      final me = SupabaseService.currentUserId;
      final myName = await SupabaseService.currentUserLabel();
      if (!mounted) return;
      setState(() {
        _people = [
          if (me != null) (id: me, name: '$myName (tú)', email: ''),
          for (final u in staff)
            if (u['active'] != false) (id: '${u['account_id']}', name: '${u['display_name'] ?? ''}', email: '${u['email'] ?? ''}'),
        ];
        _loading = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = _err(e);
        });
      }
    }
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      await SupabaseService.adminSetOtpRule(widget.criterion.key, _require, _sel.toList());
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = _err(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final me = SupabaseService.currentUserId;
    return AlertDialog(
      title: Text(widget.criterion.title),
      content: SizedBox(
        width: 420,
        child: _loading
            ? const SizedBox(height: 80, child: Center(child: CircularProgressIndicator()))
            : SingleChildScrollView(
                child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Pedir código', style: TextStyle(fontWeight: FontWeight.w700)),
                    subtitle: Text(_require ? widget.criterion.what : 'Desactivado: se hace sin pedir código.', style: const TextStyle(fontSize: 12)),
                    value: _require,
                    onChanged: (v) => setState(() => _require = v),
                  ),
                  const Divider(height: 14),
                  Text('¿Quién autoriza? Reciben por correo el código; quien lo pide elige a una de estas personas. Si no marcas a nadie, no se pide código.',
                      style: TextStyle(fontSize: 12.5, color: _require ? cs.onSurfaceVariant : cs.onSurfaceVariant.withAlpha(120))),
                  const SizedBox(height: 8),
                  for (final p in _people)
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      value: _sel.contains(p.id),
                      title: Text(p.name),
                      subtitle: p.email.isEmpty ? null : Text(p.email, style: const TextStyle(fontSize: 12)),
                      onChanged: _require ? (v) => setState(() => v == true ? _sel.add(p.id) : _sel.remove(p.id)) : null,
                    ),
                  if (_require && !_sel.any((id) => id != me))
                    Container(
                      margin: const EdgeInsets.only(top: 8),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(color: const Color(0xFFFEF3C7), borderRadius: BorderRadius.circular(10)),
                      child: const Text('Nadie puede autorizar lo suyo: si solo está marcado tu usuario, lo que hagas tú NO pide código. Marca al menos a otra persona.',
                          style: TextStyle(fontSize: 12.5, color: Color(0xFF92400E), fontWeight: FontWeight.w600)),
                    ),
                  if (_error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_error!, style: TextStyle(color: cs.error, fontSize: 12.5))),
                ]),
              ),
      ),
      actions: [
        TextButton(onPressed: _saving ? null : () => Navigator.pop(context), child: const Text('Cancelar')),
        FilledButton(onPressed: _saving || _loading ? null : _save, child: const Text('Guardar')),
      ],
    );
  }
}
