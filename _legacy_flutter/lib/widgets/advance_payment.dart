import 'dart:async';
import 'package:flutter/material.dart';
import '../screens/cobranza_register_screen.dart';
import '../services/supabase_service.dart';

/// Pago adelantado desde Cobranza: el cliente paga sin tener factura abierta. Se busca el cliente (el servidor devuelve
/// solo los que coinciden, no toda la lista) y se registra el pago; al confirmarlo queda como saldo a favor suyo y se aplica
/// solo a su próximo pedido a crédito. Devuelve true si se registró.
Future<bool> startAdvancePayment(BuildContext context, {bool immediate = false}) async {
  final picked = await showDialog<({int id, String name, String? rif})>(context: context, builder: (_) => const _ClientSearchDialog());
  if (picked == null || !context.mounted) return false;
  // se abre dentro de la misma pantalla (como el detalle de una factura), no con el aspecto del vendedor
  final ok = await Navigator.of(context).push<bool>(MaterialPageRoute(
    builder: (_) => CobranzaRegisterScreen(clientName: picked.name, invoices: const [], advanceClientId: picked.id, immediate: immediate),
  ));
  return ok == true;
}

class _ClientSearchDialog extends StatefulWidget {
  const _ClientSearchDialog();

  @override
  State<_ClientSearchDialog> createState() => _ClientSearchDialogState();
}

class _ClientSearchDialogState extends State<_ClientSearchDialog> {
  final _q = TextEditingController();
  Timer? _debounce;
  List<({int id, String name, String? rif})> _list = [];
  bool _busy = false, _failed = false;
  int _seq = 0; // solo vale la respuesta de la última búsqueda

  @override
  void dispose() {
    _debounce?.cancel();
    _q.dispose();
    super.dispose();
  }

  void _onChanged(String v) {
    _debounce?.cancel();
    final text = v.trim();
    if (text.length < 2) {
      setState(() {
        _list = [];
        _busy = false;
        _failed = false;
      });
      return;
    }
    setState(() => _busy = true);
    _debounce = Timer(const Duration(milliseconds: 350), () => _search(text));
  }

  Future<void> _search(String text) async {
    final mine = ++_seq;
    try {
      final r = await SupabaseService.searchClientsCobranza(text);
      if (!mounted || mine != _seq) return;
      setState(() {
        _list = r;
        _busy = false;
        _failed = false;
      });
    } catch (_) {
      if (!mounted || mine != _seq) return;
      setState(() {
        _busy = false;
        _failed = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final typed = _q.text.trim().length >= 2;
    return AlertDialog(
      title: const Text('¿De qué cliente es el pago?'),
      content: SizedBox(
        width: 420,
        height: 400,
        child: Column(children: [
          TextField(
            controller: _q,
            autofocus: true,
            decoration: const InputDecoration(prefixIcon: Icon(Icons.search_rounded), hintText: 'Escribe el nombre o el RIF del cliente', isDense: true),
            onChanged: _onChanged,
          ),
          const SizedBox(height: 8),
          if (_busy) const LinearProgressIndicator(minHeight: 2),
          Expanded(
            child: !typed
                ? const Center(child: Text('Escribe al menos 2 letras para buscar.', style: TextStyle(color: Colors.black54)))
                : _failed
                    ? const Center(child: Text('No se pudo buscar. Intenta de nuevo.'))
                    : _list.isEmpty
                        ? Center(child: Text(_busy ? '' : 'Ningún cliente coincide.'))
                        : ListView.builder(
                            itemCount: _list.length,
                            itemBuilder: (_, i) => ListTile(
                              dense: true,
                              title: Text(_list[i].name),
                              subtitle: (_list[i].rif ?? '').isEmpty ? null : Text(_list[i].rif!),
                              onTap: () => Navigator.pop(context, _list[i]),
                            ),
                          ),
          ),
        ]),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancelar'))],
    );
  }
}
