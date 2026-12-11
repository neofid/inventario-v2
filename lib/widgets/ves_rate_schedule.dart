import 'dart:async';
import 'package:flutter/material.dart';
import '../services/supabase_service.dart';

/// Cómo se actualiza la tasa Binance USDT/VES que usa la cobranza:
/// variable (cada 10 min), por franjas horarias (congelada hasta la siguiente franja) o fija.
class VesRateSchedule extends StatefulWidget {
  final VoidCallback? onSaved;
  const VesRateSchedule({super.key, this.onSaved});

  @override
  State<VesRateSchedule> createState() => _VesRateScheduleState();
}

class _VesRateScheduleState extends State<VesRateSchedule> {
  static const _zones = {
    'America/Bogota': 'Colombia (UTC-5)',
    'America/Caracas': 'Venezuela (UTC-4)',
  };

  bool _loading = true;
  bool _saving = false;
  bool _saved = false; // mostró "Guardado" tras el último cambio
  String? _warn; // el cambio actual no se puede guardar todavía (se explica debajo)
  Timer? _debounce;
  String _mode = 'variable';
  List<({String start, String end})> _windows = [];
  String _tz = 'America/Bogota';
  final _fixedCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _fixedCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final s = await SupabaseService.getVesRateSettings();
      if (!mounted) return;
      setState(() {
        _mode = s.mode;
        _windows = s.windows.isEmpty ? [(start: '08:00', end: '12:00'), (start: '13:00', end: '18:00')] : [...s.windows];
        _tz = _zones.containsKey(s.tz) ? s.tz : 'America/Bogota';
        _fixedCtrl.text = s.fixedRate == null ? '' : s.fixedRate!.toString().replaceAll('.', ',');
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  String _hhmm(String v) => v.length >= 5 ? v.substring(0, 5) : v;

  /// Muestra la hora en formato de 12 horas (08:00 -> 8:00 a. m.); se guarda en 24 h.
  String _h12(String v) {
    final p = _hhmm(v).split(':');
    final h = int.tryParse(p[0]) ?? 0;
    final m = p.length > 1 ? p[1] : '00';
    final h12 = h % 12 == 0 ? 12 : h % 12;
    return '$h12:$m ${h < 12 ? 'a. m.' : 'p. m.'}';
  }

  /// Lista desplegable de horas de 30 en 30 minutos (si la franja trae otra hora guardada, también aparece).
  Widget _timeDrop(int i, bool start) {
    final cs = Theme.of(context).colorScheme;
    final value = _hhmm(start ? _windows[i].start : _windows[i].end);
    final options = <String>[
      for (var h = 0; h < 24; h++) ...['${h.toString().padLeft(2, '0')}:00', '${h.toString().padLeft(2, '0')}:30'],
    ];
    if (!options.contains(value)) options.add(value);
    options.sort();
    return Expanded(
      child: DropdownButtonFormField<String>(
        key: ValueKey('t$i$start$value'),
        initialValue: value,
        isExpanded: true,
        isDense: true,
        menuMaxHeight: 320,
        decoration: InputDecoration(
          labelText: start ? 'Desde' : 'Hasta',
          isDense: true,
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: cs.outlineVariant)),
        ),
        items: [for (final o in options) DropdownMenuItem(value: o, child: Text(_h12(o), style: const TextStyle(fontSize: 14)))],
        onChanged: (v) {
          if (v == null) return;
          setState(() => _windows[i] = start ? (start: v, end: _windows[i].end) : (start: _windows[i].start, end: v));
          _touch();
        },
      ),
    );
  }

  /// Atajo: agrega una franja ya armada (Mañana, Tarde o Día completo).
  void _addPreset(String start, String end) {
    setState(() => _windows.add((start: start, end: end)));
    _touch();
  }

  /// Autoguardado: cada cambio se guarda solo, medio segundo después del último toque.
  void _touch() {
    _debounce?.cancel();
    setState(() => _saved = false);
    _debounce = Timer(const Duration(milliseconds: 600), _save);
  }

  Future<void> _save() async {
    double? fixed;
    if (_mode == 'fija') {
      fixed = double.tryParse(_fixedCtrl.text.trim().replaceAll('.', '').replaceAll(',', '.'));
      if (fixed == null || fixed <= 0) {
        if (mounted) setState(() => _warn = 'Escribe la tasa fija en Bs. para que se guarde.');
        return;
      }
    }
    if (_mode == 'franjas') {
      for (final w in _windows) {
        if (_hhmm(w.start).compareTo(_hhmm(w.end)) >= 0) {
          if (mounted) setState(() => _warn = 'En cada franja, la hora de inicio debe ser menor que la de fin (no se guarda hasta corregirlo).');
          return;
        }
      }
    }
    setState(() {
      _saving = true;
      _warn = null;
    });
    try {
      await SupabaseService.setVesRateSettings(mode: _mode, windows: _windows, tz: _tz, fixedRate: fixed);
      if (!mounted) return;
      setState(() => _saved = true);
      widget.onSaved?.call();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('No se pudo guardar: $e')));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return ExpansionTile(
      leading: const Icon(Icons.schedule_rounded),
      title: const Text('Cómo se actualiza la tasa', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
      subtitle: Text(
        _loading
            ? ''
            : switch (_mode) {
                'franjas' => 'Por franjas: ${_windows.map((w) => '${_h12(w.start)} – ${_h12(w.end)}').join(' y ')}',
                'fija' => 'Tasa fija',
                _ => 'Variable (cada 10 min)',
              },
        style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
      ),
      childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_loading)
          const Padding(padding: EdgeInsets.all(12), child: Center(child: CircularProgressIndicator()))
        else ...[
          _modeTile('variable', 'Variable', 'Se actualiza sola, a cualquier hora (cada 10 minutos).'),
          _modeTile('franjas', 'Por franjas horarias', 'Toma la tasa al iniciar cada franja y la mantiene hasta que empiece la siguiente.'),
          _modeTile('fija', 'Fija', 'Una tasa que escribes tú y no cambia hasta que la edites.'),
          if (_mode == 'franjas') ...[
            const SizedBox(height: 6),
            Wrap(spacing: 8, children: [
              ActionChip(label: const Text('Mañana 8–12'), onPressed: () => _addPreset('08:00', '12:00')),
              ActionChip(label: const Text('Tarde 1–6'), onPressed: () => _addPreset('13:00', '18:00')),
              ActionChip(label: const Text('Día completo'), onPressed: () => _addPreset('00:00', '23:30')),
            ]),
            const SizedBox(height: 8),
            for (var i = 0; i < _windows.length; i++)
              Align(
                alignment: Alignment.centerLeft,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 460),
                  child: Container(
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.fromLTRB(12, 8, 4, 10),
                    decoration: BoxDecoration(color: cs.surfaceContainerHighest.withAlpha(60), borderRadius: BorderRadius.circular(14)),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Row(children: [
                        Text('Franja ${i + 1}', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                        const Spacer(),
                        IconButton(
                          tooltip: 'Quitar franja',
                          visualDensity: VisualDensity.compact,
                          icon: const Icon(Icons.close_rounded, size: 18),
                          onPressed: _windows.length <= 1
                              ? null
                              : () {
                                  setState(() => _windows.removeAt(i));
                                  _touch();
                                },
                        ),
                      ]),
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: Row(children: [
                          _timeDrop(i, true),
                          Padding(padding: const EdgeInsets.symmetric(horizontal: 8), child: Text('a', style: TextStyle(color: cs.onSurfaceVariant))),
                          _timeDrop(i, false),
                        ]),
                      ),
                    ]),
                  ),
                ),
              ),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () {
                  setState(() => _windows.add((start: '08:00', end: '12:00')));
                  _touch();
                },
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text('Agregar franja'),
              ),
            ),
            const SizedBox(height: 4),
            DropdownButtonFormField<String>(
              initialValue: _tz,
              decoration: const InputDecoration(labelText: 'Zona horaria de las franjas', isDense: true),
              items: [for (final e in _zones.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
              onChanged: (v) {
                setState(() => _tz = v ?? _tz);
                _touch();
              },
            ),
            const SizedBox(height: 6),
            Text(
              'Entre una franja y la siguiente (por ejemplo de 12:00 m. a 1:00 p. m. y después de las 6:00 p. m.) se mantiene la tasa de la última franja.',
              style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
            ),
          ],
          if (_mode == 'fija') ...[
            const SizedBox(height: 6),
            SizedBox(
              width: 260,
              child: TextField(
                controller: _fixedCtrl,
                onChanged: (_) => _touch(),
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(labelText: 'Tasa fija (Bs por USDT)', isDense: true, prefixText: 'Bs. '),
              ),
            ),
          ],
          const SizedBox(height: 10),
          Align(
            alignment: Alignment.centerRight,
            child: _warn != null
                ? Text(_warn!, style: TextStyle(fontSize: 12, color: cs.error))
                : _saving
                    ? const SizedBox(height: 16, width: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : Text(_saved ? '✓ Guardado automáticamente' : '', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
          ),
        ],
      ],
    );
  }

  Widget _modeTile(String value, String title, String subtitle) {
    final selected = _mode == value;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      dense: true,
      leading: Icon(selected ? Icons.radio_button_checked : Icons.radio_button_off,
          color: selected ? Theme.of(context).colorScheme.primary : null),
      title: Text(title),
      subtitle: Text(subtitle),
      onTap: () {
        setState(() => _mode = value);
        _touch();
      },
    );
  }
}
