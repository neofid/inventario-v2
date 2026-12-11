import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _zones = {
  'America/Caracas': 'Venezuela (Caracas, UTC-4)',
  'America/Bogota': 'Colombia (Bogotá, UTC-5)',
};
const _dayNames = {1: 'Lun', 2: 'Mar', 3: 'Mié', 4: 'Jue', 5: 'Vie', 6: 'Sáb', 7: 'Dom'};
final _emailRe = RegExp(r'^[^\s@<>"]+@[^\s@<>"]+\.[^\s@<>"]{2,}$');

String _hourLabel(int h) => '${h % 12 == 0 ? 12 : h % 12}:00 ${h < 12 ? 'a. m.' : 'p. m.'}';

/// Respaldo diario por correo: activar, a qué horas, qué días, a qué correos y con qué contraseña. Solo lo ve y lo cambia el administrador.
class BackupEmailPanel extends StatefulWidget {
  const BackupEmailPanel({super.key});

  @override
  State<BackupEmailPanel> createState() => _BackupEmailPanelState();
}

class _BackupEmailPanelState extends State<BackupEmailPanel> {
  bool _loading = true;
  bool _allowed = true; // false si quien mira no es administrador
  bool _saving = false;
  bool _sending = false;
  bool _dirty = false;
  String? _msg;
  bool _msgOk = true;

  bool _enabled = false;
  List<int> _hours = [2];
  Set<int> _days = {1, 2, 3, 4, 5, 6, 7};
  String _tz = 'America/Caracas';
  List<String> _recipients = [];
  bool _hasPassword = false;
  bool _clearPassword = false;
  bool _keepCopy = true;
  bool _includeData = true; // los datos de todas las tablas
  bool _includeCxc = true; // PDF detallado de cuentas por cobrar
  bool _includeCxp = false; // PDF detallado de cuentas por pagar
  bool _pdfSeparate = false; // los PDF también como adjuntos aparte (sin contraseña)
  String? _lastStatus, _lastDetail;
  DateTime? _lastSent;
  int? _lastBytes;
  final _emailCtrl = TextEditingController();
  final _passCtrl = TextEditingController();
  String? _emailError;

  SupabaseClient get _db => Supabase.instance.client;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _emailCtrl.dispose();
    _passCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final rows = await _db.rpc('get_backup_settings') as List;
      if (!mounted) return;
      if (rows.isEmpty) {
        setState(() {
          _allowed = false;
          _loading = false;
        });
        return;
      }
      final r = Map<String, dynamic>.from(rows.first as Map);
      setState(() {
        _enabled = r['enabled'] as bool? ?? false;
        _hours = [for (final h in (r['hours'] as List? ?? const [2])) (h as num).toInt()]..sort();
        _days = {for (final d in (r['days'] as List? ?? const [1, 2, 3, 4, 5, 6, 7])) (d as num).toInt()};
        _tz = _zones.containsKey(r['tz']) ? r['tz'] as String : 'America/Caracas';
        _recipients = [for (final e in (r['recipients'] as List? ?? const [])) '$e'];
        _hasPassword = r['has_password'] as bool? ?? false;
        _keepCopy = r['keep_copy'] as bool? ?? true;
        _includeData = r['include_data'] as bool? ?? true;
        _includeCxc = r['include_cxc_pdf'] as bool? ?? true;
        _includeCxp = r['include_cxp_pdf'] as bool? ?? false;
        _pdfSeparate = r['pdf_separate'] as bool? ?? false;
        _lastStatus = r['last_status'] as String?;
        _lastDetail = r['last_detail'] as String?;
        _lastBytes = (r['last_bytes'] as num?)?.toInt();
        _lastSent = r['last_sent_at'] == null ? null : DateTime.parse(r['last_sent_at'] as String).toLocal();
        _loading = false;
        _dirty = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _loading = false;
          _msg = 'No se pudo cargar la configuración del respaldo.';
          _msgOk = false;
        });
      }
    }
  }

  void _touch(VoidCallback f) => setState(() {
        f();
        _dirty = true;
        _msg = null;
      });

  void _addEmail() {
    final e = _emailCtrl.text.trim().toLowerCase();
    if (e.isEmpty) return;
    if (!_emailRe.hasMatch(e)) {
      setState(() => _emailError = 'Escribe un correo válido');
      return;
    }
    if (_recipients.length >= 10) {
      setState(() => _emailError = 'Máximo 10 correos');
      return;
    }
    if (!_recipients.contains(e)) _touch(() => _recipients.add(e));
    setState(() {
      _emailCtrl.clear();
      _emailError = null;
    });
  }

  Future<bool> _save() async {
    // el correo que quedó escrito sin agregar también se toma
    if (_emailCtrl.text.trim().isNotEmpty) _addEmail();
    if (_emailError != null) return false;
    if (!_includeData && !_includeCxc && !_includeCxp) {
      setState(() {
        _msg = 'Elige qué enviar: los datos, el PDF de cuentas por cobrar o el de cuentas por pagar.';
        _msgOk = false;
      });
      return false;
    }
    setState(() {
      _saving = true;
      _msg = null;
    });
    try {
      await _db.rpc('set_backup_settings', params: {
        'p_enabled': _enabled,
        'p_hours': _hours,
        'p_days': _days.toList()..sort(),
        'p_tz': _tz,
        'p_recipients': _recipients,
        'p_password': _passCtrl.text.trim().isEmpty ? null : _passCtrl.text.trim(),
        'p_clear_password': _clearPassword,
        'p_keep_copy': _keepCopy,
        'p_include_data': _includeData,
        'p_include_cxc_pdf': _includeCxc,
        'p_include_cxp_pdf': _includeCxp,
        'p_pdf_separate': (_includeCxc || _includeCxp) && _pdfSeparate,
      });
      if (!mounted) return true;
      _passCtrl.clear();
      setState(() {
        _saving = false;
        _dirty = false;
        if (_clearPassword) _hasPassword = false;
        _clearPassword = false;
        _msg = 'Guardado';
        _msgOk = true;
      });
      await _load();
      return true;
    } catch (e) {
      if (!mounted) return false;
      final m = '$e'.contains('message: ') ? '$e'.split('message: ').last.split(', code').first : 'No se pudo guardar. Intenta de nuevo.';
      setState(() {
        _saving = false;
        _msg = m;
        _msgOk = false;
      });
      return false;
    }
  }

  Future<void> _sendNow() async {
    if (_dirty && !await _save()) return;
    if (_recipients.isEmpty) {
      setState(() {
        _msg = 'Agrega al menos un correo para enviar el respaldo.';
        _msgOk = false;
      });
      return;
    }
    setState(() {
      _sending = true;
      _msg = null;
    });
    try {
      final res = await _db.functions.invoke('send-daily-backup', body: {'mode': 'now'});
      final d = res.data is Map ? Map<String, dynamic>.from(res.data as Map) : <String, dynamic>{};
      final sent = (d['enviados'] as num?)?.toInt() ?? 0;
      if (!mounted) return;
      setState(() {
        _sending = false;
        _msg = sent > 0 ? 'Respaldo enviado a $sent correo${sent == 1 ? '' : 's'}.' : 'No se pudo enviar el respaldo. Revisa los correos.';
        _msgOk = sent > 0;
      });
      await _load();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _sending = false;
        _msg = 'No se pudo enviar el respaldo ahora. Intenta de nuevo en un momento.';
        _msgOk = false;
      });
    }
  }

  String _daysSummary() {
    if (_days.length == 7) return 'todos los días';
    if (_days.length == 5 && !_days.contains(6) && !_days.contains(7)) return 'de lunes a viernes';
    return (_days.toList()..sort()).map((d) => _dayNames[d]!).join(', ');
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    if (_loading) return const Padding(padding: EdgeInsets.all(20), child: Center(child: CircularProgressIndicator(strokeWidth: 2)));
    if (!_allowed) return const SizedBox.shrink();
    final dt = DateFormat('dd/MM/yyyy hh:mm a', 'es');
    Widget label(String t) => Padding(padding: const EdgeInsets.only(top: 14, bottom: 6), child: Text(t, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)));
    Widget chip(String text, bool on, VoidCallback tap) => FilterChip(label: Text(text), selected: on, onSelected: (_) => tap(), visualDensity: VisualDensity.compact);

    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const Icon(Icons.forward_to_inbox_rounded, color: Color(0xFFF2600C)),
            const SizedBox(width: 10),
            const Expanded(child: Text('Respaldo diario por correo', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15))),
            Switch(value: _enabled, onChanged: (v) => _touch(() => _enabled = v)),
          ]),
          Text(
            _enabled
                ? 'Se envía un archivo comprimido (.zip) con lo que elijas abajo, ${_daysSummary()}, a las ${_hours.map(_hourLabel).join(' y ')} (${_zones[_tz]}).'
                : 'Desactivado. Actívalo para recibir cada día un archivo comprimido con tus datos o con los PDF de cuentas por cobrar y por pagar.',
            style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
          ),
          label('Correos que lo reciben'),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final e in _recipients)
              InputChip(label: Text(e), onDeleted: () => _touch(() => _recipients.remove(e)), visualDensity: VisualDensity.compact),
            if (_recipients.isEmpty) Text('Todavía no hay correos.', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
          ]),
          const SizedBox(height: 8),
          Row(children: [
            Expanded(
              child: TextField(
                controller: _emailCtrl,
                keyboardType: TextInputType.emailAddress,
                decoration: InputDecoration(isDense: true, labelText: 'Agregar correo', errorText: _emailError),
                onChanged: (_) => setState(() => _emailError = null),
                onSubmitted: (_) => _addEmail(),
              ),
            ),
            const SizedBox(width: 8),
            OutlinedButton.icon(onPressed: _addEmail, icon: const Icon(Icons.add_rounded, size: 18), label: const Text('Agregar')),
          ]),
          label('Días de la semana'),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final d in _dayNames.entries)
              chip(d.value, _days.contains(d.key), () => _touch(() {
                    if (_days.contains(d.key)) {
                      if (_days.length > 1) _days.remove(d.key);
                    } else {
                      _days.add(d.key);
                    }
                  })),
            ActionChip(label: const Text('Todos'), visualDensity: VisualDensity.compact, onPressed: () => _touch(() => _days = {1, 2, 3, 4, 5, 6, 7})),
            ActionChip(label: const Text('Lun a Vie'), visualDensity: VisualDensity.compact, onPressed: () => _touch(() => _days = {1, 2, 3, 4, 5})),
          ]),
          label('Horas de envío (hasta 6 al día)'),
          Wrap(spacing: 6, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
            for (final h in _hours)
              InputChip(label: Text(_hourLabel(h)), onDeleted: _hours.length > 1 ? () => _touch(() => _hours.remove(h)) : null, visualDensity: VisualDensity.compact),
            if (_hours.length < 6)
              PopupMenuButton<int>(
                tooltip: 'Agregar una hora',
                onSelected: (h) => _touch(() {
                  if (!_hours.contains(h)) _hours = [..._hours, h]..sort();
                }),
                itemBuilder: (_) => [for (var h = 0; h < 24; h++) PopupMenuItem(value: h, child: Text(_hourLabel(h)))],
                child: Chip(avatar: const Icon(Icons.add_rounded, size: 16), label: const Text('Hora'), visualDensity: VisualDensity.compact),
              ),
          ]),
          label('Zona horaria'),
          DropdownButtonFormField<String>(
            value: _tz,
            isDense: true,
            decoration: const InputDecoration(isDense: true),
            items: [for (final z in _zones.entries) DropdownMenuItem(value: z.key, child: Text(z.value))],
            onChanged: (v) => _touch(() => _tz = v ?? _tz),
          ),
          label('Contraseña del archivo (opcional)'),
          TextField(
            controller: _passCtrl,
            obscureText: true,
            decoration: InputDecoration(
              isDense: true,
              hintText: _hasPassword && !_clearPassword ? 'Ya tiene contraseña; escribe otra para cambiarla' : 'Mínimo 8 caracteres',
              suffixIcon: _hasPassword && !_clearPassword
                  ? TextButton(onPressed: () => _touch(() => _clearPassword = true), child: const Text('Quitar'))
                  : null,
            ),
            onChanged: (_) => _touch(() => _clearPassword = false),
          ),
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              _clearPassword ? 'Al guardar se quitará la contraseña: el archivo saldrá sin ella.' : 'Con contraseña el archivo va cifrado (AES-256). Ábrelo con 7-Zip, WinRAR o Keka; el explorador de Windows no lo abre.',
              style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
            ),
          ),
          label('Qué enviar (elige una o varias)'),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            controlAffinity: ListTileControlAffinity.leading,
            title: const Text('Datos de todas las tablas', style: TextStyle(fontSize: 13)),
            subtitle: const Text('Un archivo por tabla (clientes, productos, cobros, bancos...), para tener tus datos a la mano.', style: TextStyle(fontSize: 11.5)),
            value: _includeData,
            onChanged: (v) => _touch(() => _includeData = v ?? false),
          ),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            controlAffinity: ListTileControlAffinity.leading,
            title: const Text('PDF de cuentas por cobrar', style: TextStyle(fontSize: 13)),
            subtitle: const Text('Resumen, antigüedad del saldo, por vendedor y cada factura con sus abonos, referencias y cuentas.', style: TextStyle(fontSize: 11.5)),
            value: _includeCxc,
            onChanged: (v) => _touch(() => _includeCxc = v ?? false),
          ),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            controlAffinity: ListTileControlAffinity.leading,
            title: const Text('PDF de cuentas por pagar', style: TextStyle(fontSize: 13)),
            subtitle: const Text('Resumen, antigüedad del saldo y cada factura de proveedor con sus pagos.', style: TextStyle(fontSize: 11.5)),
            value: _includeCxp,
            onChanged: (v) => _touch(() => _includeCxp = v ?? false),
          ),
          if (_includeCxc || _includeCxp)
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: const Text('Enviar los PDF también como adjuntos aparte', style: TextStyle(fontSize: 13)),
              subtitle: const Text('Se abren sin descomprimir, pero esas copias van sin contraseña.', style: TextStyle(fontSize: 11.5)),
              value: _pdfSeparate,
              onChanged: (v) => _touch(() => _pdfSeparate = v),
            ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: const Text('Guardar también una copia privada en el sistema', style: TextStyle(fontSize: 13)),
            value: _keepCopy,
            onChanged: (v) => _touch(() => _keepCopy = v),
          ),
          const SizedBox(height: 4),
          Wrap(spacing: 10, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
            FilledButton.icon(
              onPressed: _saving || _sending || !_dirty ? null : _save,
              icon: _saving ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white)) : const Icon(Icons.save_outlined, size: 18),
              label: Text(_saving ? 'Guardando…' : 'Guardar cambios'),
            ),
            OutlinedButton.icon(
              onPressed: _saving || _sending ? null : _sendNow,
              icon: _sending ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.send_rounded, size: 18),
              label: Text(_sending ? 'Enviando…' : 'Enviar un respaldo ahora'),
            ),
            if (_msg != null) Text(_msg!, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: _msgOk ? const Color(0xFF16A34A) : cs.error)),
          ]),
          if (_lastStatus != null) ...[
            const Divider(height: 24),
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(_lastStatus == 'ok' ? Icons.check_circle_outline_rounded : Icons.error_outline_rounded, size: 18, color: _lastStatus == 'ok' ? const Color(0xFF16A34A) : cs.error),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  [
                    if (_lastSent != null) 'Último envío: ${dt.format(_lastSent!)}',
                    if (_lastBytes != null && _lastBytes! > 0) _lastBytes! >= 1048576 ? '${(_lastBytes! / 1048576).toStringAsFixed(1)} MB' : '${(_lastBytes! / 1024).round()} KB',
                    if (_lastDetail != null) _lastDetail!,
                  ].join(' · '),
                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                ),
              ),
            ]),
          ],
          const SizedBox(height: 6),
          Text('No incluye claves, códigos ni tokens de acceso, ni las imágenes (solo su lista). No reemplaza el respaldo automático de Supabase, que es el que restaura todo.',
              style: TextStyle(fontSize: 11.5, fontStyle: FontStyle.italic, color: cs.onSurfaceVariant)),
        ]),
      ),
    );
  }
}
