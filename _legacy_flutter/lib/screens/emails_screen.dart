import 'dart:async';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'email_campaign_editor.dart';

final _emailRe = RegExp(r'^[^\s@<>"]+@[^\s@<>"]+\.[^\s@<>"]{2,}$');

String emailErr(Object e) => e is PostgrestException ? e.message : '$e';

Future<dynamic> emailRpc(String name, [Map<String, dynamic>? params]) => Supabase.instance.client.rpc(name, params: params);

/// Módulo Correos: qué correos se envían (y a quién) y las campañas comerciales. Todo es configurable, nada va fijo en el código:
/// cada tipo de correo es una fila del catálogo con su interruptor, destinatarios, asunto y texto.
class EmailsScreen extends StatefulWidget {
  const EmailsScreen({super.key});

  @override
  State<EmailsScreen> createState() => _EmailsScreenState();
}

class _EmailsScreenState extends State<EmailsScreen> with SingleTickerProviderStateMixin {
  late final TabController _tabs = TabController(length: 2, vsync: this);

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Correos'),
        bottom: TabBar(controller: _tabs, tabs: const [Tab(text: 'Automáticos'), Tab(text: 'Campañas')]),
      ),
      body: TabBarView(controller: _tabs, children: [
        _AutomaticTab(goCampaigns: () => _tabs.animateTo(1)),
        const _CampaignsTab(),
      ]),
    );
  }
}

// ======================= Automáticos =======================

class _AutomaticTab extends StatefulWidget {
  final VoidCallback goCampaigns;
  const _AutomaticTab({required this.goCampaigns});

  @override
  State<_AutomaticTab> createState() => _AutomaticTabState();
}

class _AutomaticTabState extends State<_AutomaticTab> {
  bool _loading = true;
  String? _error;
  List<Map<String, dynamic>> _types = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await emailRpc('get_email_settings') as List;
      if (!mounted) return;
      setState(() {
        _types = [for (final e in r) Map<String, dynamic>.from(e as Map)];
        _loading = false;
        _error = null;
      });
    } catch (e) {
      if (mounted) setState(() {
            _loading = false;
            _error = emailErr(e);
          });
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) return Center(child: Text(_error!, style: TextStyle(color: cs.error)));
    final cats = <String>[];
    for (final t in _types) {
      if (!cats.contains(t['category'])) cats.add(t['category'] as String);
    }
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 820),
        child: ListView(padding: const EdgeInsets.all(16), children: [
          Text('Aquí decides qué correos se envían, a quién y con qué texto. Los que dicen "Posible envío" todavía no están disponibles y no se envían.',
              style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant)),
          for (final cat in cats) ...[
            Padding(padding: const EdgeInsets.fromLTRB(2, 18, 0, 8), child: Text(cat, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800))),
            for (final t in _types.where((t) => t['category'] == cat)) _TypeCard(key: ValueKey(t['kind']), t: t, goCampaigns: widget.goCampaigns),
          ],
        ]),
      ),
    );
  }
}

class _TypeCard extends StatefulWidget {
  final Map<String, dynamic> t;
  final VoidCallback goCampaigns;
  const _TypeCard({super.key, required this.t, required this.goCampaigns});

  @override
  State<_TypeCard> createState() => _TypeCardState();
}

class _TypeCardState extends State<_TypeCard> {
  late bool _enabled = widget.t['enabled'] == true;
  late bool _client = (widget.t['recipients'] as Map?)?['client'] != false && (widget.t['recipients'] as Map?)?.containsKey('client') == true;
  late bool _company = (widget.t['recipients'] as Map?)?['company'] == true;
  late List<String> _extras = [for (final e in ((widget.t['recipients'] as Map?)?['extra'] as List? ?? const [])) '$e'];
  late final TextEditingController _subject = TextEditingController(text: widget.t['subject'] as String? ?? '');
  late final TextEditingController _intro = TextEditingController(text: widget.t['intro'] as String? ?? '');
  final _extraCtrl = TextEditingController();
  bool _saving = false;
  bool _dirty = false;

  String get _mode => widget.t['mode'] as String;
  bool get _implemented => widget.t['implemented'] == true;
  bool get _configurable => _mode == 'auto' || _mode == 'posible';

  @override
  void dispose() {
    _subject.dispose();
    _intro.dispose();
    _extraCtrl.dispose();
    super.dispose();
  }

  Future<void> _save({bool? enabled}) async {
    setState(() => _saving = true);
    try {
      await emailRpc('set_email_setting', {
        'p_kind': widget.t['kind'],
        'p_enabled': enabled ?? _enabled,
        'p_recipients': {'client': _client, 'company': _company, 'extra': _extras},
        'p_subject': widget.t['supports_text'] == true ? _subject.text : null,
        'p_intro': widget.t['supports_text'] == true ? _intro.text : null,
      });
      if (!mounted) return;
      setState(() {
        if (enabled != null) _enabled = enabled;
        _dirty = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Guardado'), duration: Duration(seconds: 1)));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(emailErr(e))));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _addExtra() {
    final v = _extraCtrl.text.trim().toLowerCase();
    if (v.isEmpty) return;
    if (!_emailRe.hasMatch(v)) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Ese correo no es válido')));
      return;
    }
    if (_extras.length >= 5) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Máximo 5 correos adicionales')));
      return;
    }
    if (!_extras.contains(v)) setState(() => _extras.add(v));
    _extraCtrl.clear();
    setState(() => _dirty = true);
  }

  Widget _badge(String text, Color color) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(color: color.withAlpha(30), borderRadius: BorderRadius.circular(8)),
        child: Text(text, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: color)),
      );

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final t = widget.t;
    final modeBadge = switch (_mode) {
      'auto' => _badge(_enabled ? 'Activo' : 'Apagado', _enabled ? const Color(0xFF16A34A) : cs.outline),
      'manual' => _badge('Manual', cs.primary),
      'system' => _badge('Siempre activo', cs.primary),
      'campaign' => _badge('Campaña', const Color(0xFF7C3AED)),
      _ => _badge('Posible envío', const Color(0xFFD97706)),
    };
    final companyEmail = t['company_email'] as String?;
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(child: Text(t['label'] as String, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14.5))),
            modeBadge,
            if (_mode == 'auto') ...[
              const SizedBox(width: 6),
              Switch(value: _enabled, onChanged: _saving ? null : (v) => _save(enabled: v)),
            ],
          ]),
          const SizedBox(height: 2),
          Text(t['description'] as String, style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
          if (_mode == 'campaign') ...[
            const SizedBox(height: 8),
            TextButton.icon(onPressed: widget.goCampaigns, icon: const Icon(Icons.campaign_outlined, size: 18), label: const Text('Crear una campaña')),
          ],
          if (_configurable) ...[
            const SizedBox(height: 10),
            Text('Quién lo recibe', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: cs.onSurfaceVariant)),
            const SizedBox(height: 4),
            Wrap(spacing: 8, runSpacing: 4, children: [
              FilterChip(label: const Text('El cliente'), selected: _client, onSelected: (v) => setState(() {
                    _client = v;
                    _dirty = true;
                  })),
              FilterChip(
                label: Text(companyEmail == null ? 'Correo de la empresa (sin configurar)' : 'La empresa ($companyEmail)'),
                selected: _company && companyEmail != null,
                onSelected: companyEmail == null ? null : (v) => setState(() {
                      _company = v;
                      _dirty = true;
                    }),
              ),
              for (final e in _extras)
                InputChip(label: Text(e), onDeleted: () => setState(() {
                      _extras.remove(e);
                      _dirty = true;
                    })),
            ]),
            const SizedBox(height: 6),
            SizedBox(
              width: 300,
              child: TextField(
                controller: _extraCtrl,
                keyboardType: TextInputType.emailAddress,
                decoration: InputDecoration(
                  isDense: true,
                  hintText: 'Agregar otro correo',
                  suffixIcon: IconButton(icon: const Icon(Icons.add_rounded), onPressed: _addExtra, tooltip: 'Agregar'),
                ),
                onSubmitted: (_) => _addExtra(),
              ),
            ),
            if (t['supports_text'] == true) ...[
              const SizedBox(height: 12),
              TextField(
                controller: _subject,
                onChanged: (_) => setState(() => _dirty = true),
                decoration: const InputDecoration(labelText: 'Asunto', isDense: true, border: OutlineInputBorder()),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _intro,
                maxLines: 3,
                onChanged: (_) => setState(() => _dirty = true),
                decoration: const InputDecoration(labelText: 'Texto del correo', isDense: true, border: OutlineInputBorder()),
              ),
              const SizedBox(height: 4),
              Text('Puedes usar {cliente}, {pedido}, {vendedor} y {empresa}.', style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
            ],
            if (_implemented && (_dirty || _saving))
              Align(
                alignment: Alignment.centerRight,
                child: Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: FilledButton(onPressed: _saving ? null : () => _save(), child: Text(_saving ? 'Guardando…' : 'Guardar cambios')),
                ),
              ),
            if (!_implemented)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text('Todavía no se puede activar: el envío se agregará más adelante.', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
              ),
          ],
        ]),
      ),
    );
  }
}

// ======================= Campañas =======================

class _CampaignsTab extends StatefulWidget {
  const _CampaignsTab();

  @override
  State<_CampaignsTab> createState() => _CampaignsTabState();
}

class _CampaignsTabState extends State<_CampaignsTab> {
  bool _loading = true;
  String? _error;
  List<Map<String, dynamic>> _items = [];
  static final _fmt = DateFormat('dd/MM/yyyy HH:mm');

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await emailRpc('list_email_campaigns') as List;
      if (!mounted) return;
      setState(() {
        _items = [for (final e in r) Map<String, dynamic>.from(e as Map)];
        _loading = false;
        _error = null;
      });
    } catch (e) {
      if (mounted) setState(() {
            _loading = false;
            _error = emailErr(e);
          });
    }
  }

  Future<void> _open([Map<String, dynamic>? c, bool duplicate = false]) async {
    final changed = await Navigator.of(context).push<bool>(MaterialPageRoute(builder: (_) => EmailCampaignEditor(campaign: c, duplicate: duplicate)));
    if (changed == true) _load();
  }

  static const _kinds = {'catalogo': 'Catálogo', 'nuevos': 'Productos nuevos', 'oferta': 'Oferta'};

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Stack(children: [
      if (_loading)
        const Center(child: CircularProgressIndicator())
      else if (_error != null)
        Center(child: Text(_error!, style: TextStyle(color: cs.error)))
      else
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 820),
            child: RefreshIndicator(
              onRefresh: _load,
              child: _items.isEmpty
                  ? ListView(children: [
                      const SizedBox(height: 80),
                      Icon(Icons.campaign_outlined, size: 56, color: cs.outlineVariant),
                      const SizedBox(height: 12),
                      Center(child: Text('Aún no hay campañas. Crea una para enviar el catálogo, productos nuevos u ofertas.', textAlign: TextAlign.center, style: TextStyle(color: cs.onSurfaceVariant))),
                    ])
                  : ListView(padding: const EdgeInsets.fromLTRB(16, 16, 16, 90), children: [
                      for (final c in _items) _tile(c, cs),
                    ]),
            ),
          ),
        ),
      Positioned(
        right: 16,
        bottom: 16,
        child: FloatingActionButton.extended(onPressed: () => _open(), icon: const Icon(Icons.add_rounded), label: const Text('Nueva campaña')),
      ),
    ]);
  }

  Widget _tile(Map<String, dynamic> c, ColorScheme cs) {
    final status = c['status'] as String;
    final color = status == 'enviada' ? const Color(0xFF16A34A) : (status == 'prueba' ? const Color(0xFFD97706) : cs.outline);
    final label = status == 'enviada' ? 'Enviada' : (status == 'prueba' ? 'Prueba (no salió a clientes)' : 'Borrador');
    final when = DateTime.tryParse('${c['sent_at'] ?? c['created_at']}')?.toLocal();
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: ListTile(
        onTap: () => status == 'borrador' ? _open(c) : _showDetail(c),
        title: Text('${c['title']}', style: const TextStyle(fontWeight: FontWeight.w700)),
        subtitle: Text('${_kinds[c['kind']] ?? c['kind']} · ${when == null ? '' : _fmt.format(when)}${status == 'enviada' ? ' · ${c['sent_count']} enviados${(c['failed_count'] ?? 0) > 0 ? ', ${c['failed_count']} con error' : ''}' : (status == 'prueba' ? ' · habría llegado a ${c['total']}' : '')}'),
        trailing: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(color: color.withAlpha(30), borderRadius: BorderRadius.circular(8)),
          child: Text(label, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: color)),
        ),
      ),
    );
  }

  Future<void> _showDetail(Map<String, dynamic> c) async {
    List<Map<String, dynamic>> rows = [];
    try {
      rows = [for (final e in (await emailRpc('get_email_campaign_recipients', {'p_campaign_id': c['id']}) as List)) Map<String, dynamic>.from(e as Map)];
    } catch (_) {}
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.85, maxWidth: 640),
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Row(children: [
              Expanded(child: Text('${c['title']}', style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800))),
              TextButton.icon(
                onPressed: () {
                  Navigator.pop(ctx);
                  _open(c, true);
                },
                icon: const Icon(Icons.copy_rounded, size: 18),
                label: const Text('Duplicar'),
              ),
            ]),
          ),
          Padding(padding: const EdgeInsets.fromLTRB(20, 2, 20, 8), child: Text('Asunto: ${c['subject']}', style: const TextStyle(fontSize: 12.5))),
          Flexible(
            child: ListView(shrinkWrap: true, padding: const EdgeInsets.fromLTRB(20, 0, 20, 20), children: [
              for (final r in rows)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text('${r['name'] ?? r['email']}'),
                  subtitle: Text('${r['email']}${r['error'] != null ? ' · ${r['error']}' : ''}'),
                  trailing: Text(switch (r['status']) { 'enviado' => 'Enviado', 'error' => 'Error', 'prueba' => 'Prueba', _ => 'Pendiente' },
                      style: TextStyle(fontWeight: FontWeight.w700, color: r['status'] == 'enviado' ? const Color(0xFF16A34A) : (r['status'] == 'error' ? Theme.of(ctx).colorScheme.error : null))),
                ),
            ]),
          ),
        ]),
      ),
    );
  }
}

Future<String?> lastTestEmail() async {
  try {
    return (await SharedPreferences.getInstance()).getString('email_test_to');
  } catch (_) {
    return null;
  }
}

Future<void> saveLastTestEmail(String v) async {
  try {
    await (await SharedPreferences.getInstance()).setString('email_test_to', v);
  } catch (_) {}
}

bool isValidEmail(String v) => _emailRe.hasMatch(v.trim());

void debounceCall(Timer? t, VoidCallback f, void Function(Timer) set) {
  t?.cancel();
  set(Timer(const Duration(milliseconds: 500), f));
}
