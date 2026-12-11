import 'package:flutter/material.dart';
import 'keyboard_inset.dart';
import 'package:intl/intl.dart';
import '../services/supabase_service.dart';

/// Cuentas de Binance conectadas para el cobro automático: se pueden agregar varias, cambiar sus claves o quitarlas.
/// Las claves se guardan cifradas en el servidor y no se vuelven a mostrar (solo los últimos 4 caracteres de la clave).
Future<void> showBinanceAccounts(BuildContext context) {
  return showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    constraints: BoxConstraints(maxWidth: 640, maxHeight: MediaQuery.of(context).size.height * 0.9),
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
    builder: (_) => KeyboardInset(child: const _BinanceAccountsSheet()),
  );
}

class _BinanceAccountsSheet extends StatefulWidget {
  const _BinanceAccountsSheet();

  @override
  State<_BinanceAccountsSheet> createState() => _BinanceAccountsSheetState();
}

class _BinanceAccountsSheetState extends State<_BinanceAccountsSheet> {
  Map<String, dynamic>? _data;
  String? _error;
  static final _when = DateFormat('dd/MM/yyyy hh:mm a', 'es');

  @override
  void initState() {
    super.initState();
    _load();
  }

  String _msg(Object e) => '$e'.replaceFirst('Exception: ', '').replaceFirst(RegExp(r'^PostgrestException\(message: '), '').split(', code:').first;

  Future<void> _load() async {
    try {
      final d = await SupabaseService.adminListBinanceAccounts();
      if (mounted) {
        setState(() {
          _data = d;
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = _msg(e));
    }
  }

  String _ago(String? iso) {
    final d = DateTime.tryParse(iso ?? '')?.toLocal();
    return d == null ? 'nunca' : _when.format(d);
  }

  Future<void> _form([Map<String, dynamic>? a]) async {
    final label = TextEditingController(text: a?['label'] as String? ?? '');
    final key = TextEditingController();
    final secret = TextEditingController();
    var enabled = a?['enabled'] as bool? ?? true;
    final isNew = a == null;
    String? error;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: Text(isNew ? 'Agregar cuenta de Binance' : 'Editar cuenta de Binance'),
          content: SizedBox(
            width: 420,
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                TextField(controller: label, autofocus: isNew, decoration: const InputDecoration(labelText: 'Nombre de la cuenta (ej.: DISERVENCA)')),
                const SizedBox(height: 10),
                TextField(controller: key, decoration: InputDecoration(labelText: 'Clave (API key)', helperText: isNew ? null : 'Termina en ${a['key_hint'] ?? '····'}. Déjala en blanco para no cambiarla.')),
                const SizedBox(height: 10),
                TextField(controller: secret, obscureText: true, decoration: InputDecoration(labelText: 'Secreto (API secret)', helperText: isNew ? null : 'Déjalo en blanco para no cambiarlo.')),
                const SizedBox(height: 8),
                Text('Crea la clave en Binance con permiso de solo lectura. Se guarda cifrada y no se vuelve a mostrar.', style: TextStyle(fontSize: 12, color: Theme.of(ctx).colorScheme.onSurfaceVariant)),
                SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Activa'), value: enabled, onChanged: (v) => setD(() => enabled = v)),
                if (error != null) Text(error!, style: TextStyle(color: Theme.of(ctx).colorScheme.error, fontSize: 12.5)),
              ]),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
            FilledButton(
              onPressed: () async {
                try {
                  await SupabaseService.adminSaveBinanceAccount(id: (a?['id'] as num?)?.toInt(), label: label.text, apiKey: key.text, apiSecret: secret.text, enabled: enabled);
                  if (ctx.mounted) Navigator.pop(ctx, true);
                } catch (e) {
                  setD(() => error = _msg(e));
                }
              },
              child: const Text('Guardar'),
            ),
          ],
        ),
      ),
    );
    if (ok == true) await _load();
  }

  Future<void> _remove(Map<String, dynamic> a) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Quitar cuenta de Binance'),
        content: Text('Se quitará "${a['label']}" y sus claves guardadas. Los pagos que ya se registraron no cambian. Esta cuenta dejará de consultarse.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Quitar')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await SupabaseService.adminDeleteBinanceAccount((a['id'] as num).toInt());
      await _load();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_msg(e))));
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final d = _data;
    final accounts = [for (final a in (d?['accounts'] as List? ?? const [])) Map<String, dynamic>.from(a as Map)];
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Conexión automática con Binance', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
          const SizedBox(height: 4),
          Text('Cada minuto se revisan los pagos recibidos en estas cuentas, se registran en Bancos y se confirman los cobros que coinciden.', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
          const SizedBox(height: 10),
          if (_error != null) Text(_error!, style: TextStyle(color: cs.error)),
          if (d == null && _error == null) const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator())),
          if (d != null)
            Flexible(
              child: ListView(shrinkWrap: true, children: [
                if (d['legacy'] == true)
                  Container(
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(color: cs.primaryContainer.withAlpha(120), borderRadius: BorderRadius.circular(12)),
                    child: Text(
                      'Hoy se usa la conexión que está configurada en el servidor (última consulta correcta: ${_ago(d['legacy_ok_at'] as String?)}). '
                      'Cuando agregues una cuenta aquí, se usarán las cuentas de esta lista en lugar de esa conexión.',
                      style: const TextStyle(fontSize: 12.5),
                    ),
                  ),
                for (final a in accounts)
                  Card(
                    margin: const EdgeInsets.only(bottom: 8),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
                      child: Row(children: [
                        Expanded(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text(a['label'] as String? ?? '', style: TextStyle(fontWeight: FontWeight.w800, color: a['enabled'] == true ? null : cs.onSurfaceVariant)),
                            Text('Clave terminada en ${a['key_hint'] ?? '····'}${a['enabled'] == true ? '' : ' · desactivada'}', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                            if ((a['last_error'] as String?)?.isNotEmpty ?? false)
                              Text('Error: ${a['last_error']}', style: TextStyle(fontSize: 12, color: cs.error, fontWeight: FontWeight.w600))
                            else
                              Text('Última consulta correcta: ${_ago(a['last_ok_at'] as String?)}', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                          ]),
                        ),
                        IconButton(tooltip: 'Editar', icon: const Icon(Icons.edit_outlined, size: 19), onPressed: () => _form(a)),
                        IconButton(tooltip: 'Quitar', icon: Icon(Icons.delete_outline_rounded, size: 19, color: cs.error), onPressed: () => _remove(a)),
                      ]),
                    ),
                  ),
                if (accounts.isEmpty && d['legacy'] != true) const Padding(padding: EdgeInsets.all(12), child: Text('Todavía no hay cuentas conectadas.')),
              ]),
            ),
          const SizedBox(height: 8),
          FilledButton.icon(onPressed: d == null ? null : () => _form(), icon: const Icon(Icons.add_rounded), label: const Text('Agregar cuenta de Binance')),
        ]),
      ),
    );
  }
}
