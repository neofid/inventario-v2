import 'package:flutter/material.dart';
import '../models/role_pedido.dart';
import '../models/role_product.dart';
import '../services/supabase_service.dart';
import '../widgets/approve_code_dialog.dart';
import '../widgets/client_credit_card.dart' show creditBlockedLines;

/// RIF normalizado (solo letras y números, en mayúsculas), igual que norm_rif() en el servidor: para encontrar
/// al cliente ya existente aunque el RIF se escriba con guiones, puntos o espacios distintos.
String _normRif(String? s) => (s ?? '').toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');

/// Diálogo de Oficina al aprobar un pedido: busca un cliente existente
/// o carga los datos de uno nuevo, y fija su límite de crédito antes de
/// aprobar (esto es lo que en el proceso original era "autorizar y
/// procesar el pedido").
Future<bool?> showOficinaApproveDialog(BuildContext context, RolePedido pedido) {
  return showDialog<bool>(
    context: context,
    builder: (_) => _ApproveDialog(pedido: pedido),
  );
}

class _ApproveDialog extends StatefulWidget {
  final RolePedido pedido;
  const _ApproveDialog({required this.pedido});

  @override
  State<_ApproveDialog> createState() => _ApproveDialogState();
}

class _ApproveDialogState extends State<_ApproveDialog> {
  List<RoleClient> _clients = [];
  RoleClient? _selected;
  bool _loading = true;
  bool _saving = false;

  final _nameCtrl = TextEditingController();
  final _rifCtrl = TextEditingController();
  final _phoneCtrl = TextEditingController();
  final _addressCtrl = TextEditingController();
  final _creditCtrl = TextEditingController();
  RoleClientCredit? _credit; // null = sin restricción conocida (cliente nuevo o aún no se consultó)
  int? _creditForId;

  @override
  void initState() {
    super.initState();
    _nameCtrl.text = widget.pedido.clientName ?? '';
    _rifCtrl.text = widget.pedido.clientRif ?? '';
    _load();
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _rifCtrl.dispose();
    _phoneCtrl.dispose();
    _addressCtrl.dispose();
    _creditCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final data = (await SupabaseService.getRoleClients()).where((c) => !c.isPending && c.active).toList();
    if (!mounted) return;
    // Si el RIF del pedido coincide con un cliente ya existente (aunque se escriba distinto), lo preselecciona
    // para no duplicarlo, y así se revisa su crédito antes de aprobar.
    RoleClient? match;
    final rif = _normRif(widget.pedido.clientRif);
    if (rif.isNotEmpty) {
      for (final c in data) {
        if (_normRif(c.rif) == rif) {
          match = c;
          break;
        }
      }
    }
    setState(() {
      _clients = data;
      _loading = false;
      if (match != null) _applyClient(match);
    });
    _loadCredit();
  }

  void _applyClient(RoleClient? c) {
    setState(() {
      _selected = c;
      if (c != null) {
        _nameCtrl.text = c.name;
        _rifCtrl.text = c.rif ?? '';
        _phoneCtrl.text = c.phone ?? '';
        _addressCtrl.text = c.address ?? '';
        _creditCtrl.text = c.creditLimit != null ? c.creditLimit!.toStringAsFixed(2) : '';
      }
    });
    _loadCredit();
  }

  /// El cliente a aprobar (elegido o encontrado por RIF, aunque esté escrito distinto): su restricción de crédito
  /// decide si hace falta el código OTP antes de aprobar.
  int? get _targetClientId {
    if (_selected != null) return _selected!.id;
    final rif = _normRif(_rifCtrl.text);
    if (rif.isEmpty) return null;
    return _clients.where((c) => _normRif(c.rif) == rif).map((c) => c.id).firstOrNull;
  }

  Future<void> _loadCredit() async {
    final id = _targetClientId;
    if (id == null) {
      if (mounted) setState(() {
        _credit = null;
        _creditForId = null;
      });
      return;
    }
    if (id == _creditForId) return;
    try {
      // siempre como si fuera a crédito: así se sabe si el cliente tiene restricción aunque el pedido sea de contado
      final r = await SupabaseService.getRoleClientCredit(id, total: widget.pedido.total, isCredit: true);
      if (mounted && _targetClientId == id) setState(() {
        _credit = r;
        _creditForId = id;
      });
    } catch (_) {}
  }

  Future<void> _approve() async {
    if (_nameCtrl.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('El cliente necesita un nombre.')));
      return;
    }
    // Cliente con restricción de crédito: antes de aprobar hace falta el código OTP de un autorizador
    // (igual a crédito que de contado). Sin el código, no se aprueba: el pedido sigue en "Nuevo".
    String? codeId;
    if (_credit?.blocked ?? false) {
      final approvers = await SupabaseService.getPedidoApprovers();
      if (!mounted) return;
      if (approvers.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Este cliente tiene restricción de crédito, pero no hay autorizadores configurados. Añádelos en Configuración > Seguridad.')));
        return;
      }
      final amount = '\$${widget.pedido.total.toStringAsFixed(2)}';
      codeId = await showDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (_) => ApproveCodeDialog(
          isPedido: true,
          approvers: approvers,
          payload: {'kind': 'pedido_credito', 'ref': widget.pedido.id},
          summary: {
            'what': 'Pedido #${widget.pedido.id}',
            'client': _nameCtrl.text.trim(),
            'amount': amount,
            'held': '',
            'reason': _credit?.reasons.join(' · ') ?? '',
            'note': 'Autorizado con código al aprobar',
          },
          headline: 'Pedido #${widget.pedido.id} · ${_nameCtrl.text.trim()}\n$amount · cliente con restricción de crédito',
        ),
      );
      if (codeId == null) return; // canceló: el pedido no se aprueba, sigue en Nuevo
    }
    setState(() => _saving = true);
    try {
      await SupabaseService.approveRolePedido(
        pedidoId: widget.pedido.id,
        clientId: _selected?.id,
        clientName: _nameCtrl.text.trim(),
        clientRif: _rifCtrl.text.trim().isEmpty ? null : _rifCtrl.text.trim(),
        clientPhone: _phoneCtrl.text.trim().isEmpty ? null : _phoneCtrl.text.trim(),
        clientAddress: _addressCtrl.text.trim().isEmpty ? null : _addressCtrl.text.trim(),
        creditLimit: double.tryParse(_creditCtrl.text.trim()),
        override: codeId != null,
        overrideNote: codeId != null ? 'Autorizado con código al aprobar' : null,
        codeId: codeId,
      );
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error: $e')));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('Aprobar pedido #${widget.pedido.id}'),
      content: SizedBox(
        width: 420,
        child: _loading
            ? const SizedBox(height: 120, child: Center(child: CircularProgressIndicator()))
            : SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Cliente existente (opcional)', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                    const SizedBox(height: 6),
                    DropdownButtonFormField<RoleClient?>(
                      initialValue: _selected,
                      isExpanded: true,
                      decoration: const InputDecoration(isDense: true, border: OutlineInputBorder()),
                      hint: const Text('Buscar / elegir cliente...'),
                      items: [
                        const DropdownMenuItem<RoleClient?>(value: null, child: Text('— Cliente nuevo —')),
                        ..._clients.map((c) => DropdownMenuItem<RoleClient?>(
                              value: c,
                              child: Text(c.name, overflow: TextOverflow.ellipsis),
                            )),
                      ],
                      onChanged: _applyClient,
                    ),
                    const SizedBox(height: 14),
                    TextField(controller: _nameCtrl, decoration: const InputDecoration(labelText: 'Nombre / razón social *')),
                    const SizedBox(height: 10),
                    TextField(controller: _rifCtrl, onChanged: (_) => _loadCredit(), decoration: const InputDecoration(labelText: 'RIF')),
                    const SizedBox(height: 10),
                    TextField(controller: _phoneCtrl, decoration: const InputDecoration(labelText: 'Teléfono')),
                    const SizedBox(height: 10),
                    TextField(controller: _addressCtrl, decoration: const InputDecoration(labelText: 'Dirección')),
                    const SizedBox(height: 10),
                    TextField(
                      controller: _creditCtrl,
                      decoration: const InputDecoration(labelText: 'Límite de crédito (\$)'),
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    ),
                    if (_credit != null) ...creditBlockedLines(context, _credit!, isCredit: true),
                  ],
                ),
              ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancelar')),
        FilledButton(
          onPressed: _saving ? null : _approve,
          child: _saving
              ? const SizedBox(height: 16, width: 16, child: CircularProgressIndicator(strokeWidth: 2))
              : const Text('Aprobar'),
        ),
      ],
    );
  }
}
