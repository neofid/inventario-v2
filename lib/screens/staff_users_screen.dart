import '../utils/login_name.dart';
import 'package:flutter/material.dart';
import '../models/seller.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../services/role_session.dart';
import '../services/supabase_service.dart';
import '../widgets/pager_bar.dart';
import '../widgets/password_fields.dart';

const _baseRoleLabels = {
  'vendedor': 'Vendedor',
  'oficina': 'Oficina',
  'almacen': 'Almacén',
  'despachador': 'Despachador',
};

const _moduleLabels = {
  'productos': 'Inventario (incluye Historial)',
  'cotizaciones': 'Cotizaciones',
  'cxc': 'Cuentas x Cobrar',
  'cxc_ver': 'Cuentas x Cobrar (solo ver, sin acciones)',
  'cxp': 'Cuentas x Pagar',
  'devoluciones': 'Devoluciones',
  'pedidos': 'Pedidos',
  'ventas': 'Ventas',
  'compras': 'Compras',
  'proveedores': 'Proveedores',
  'clientes': 'Clientes',
  'reportes': 'Reportes',
  'cajachica': 'Flujo de Caja',
  'contabilidad': 'Contabilidad',
  'correos': 'Correos',
  'comisiones': 'Aliados comerciales (comisiones)',
  'nomina': 'Nómina (sueldos de empleados)',
  'config': 'Configuración',
  'comprobantes': 'Ver comprobantes de venta',
  'tasas': 'Cambiar tasas de cambio',
  'cobranza_confirmar': 'Registrar cobros ya confirmados',
  'cobranza_anular': 'Anular pagos y abonos',
  'cobranza_tasa': 'Cambiar la tasa de un pago al cobrar',
};

/// Partes de un módulo que se pueden quitar por separado. Si el módulo está marcado, sus partes van incluidas;
/// al desmarcar una se guarda como "-clave" y esa opción desaparece del menú de esos usuarios.
const _subModules = {
  'pedidos': {'rutas': 'Rutas', 'camiones': 'Camiones', 'vendedores': 'Vendedores', 'despachadores': 'Despachadores', 'almacenes': 'Almacenes'},
  'compras': {'compras_locales': 'Nacionales', 'compras_importaciones': 'Importaciones', 'compras_historial': 'Historial'},
  'clientes': {'credito': 'Reglas de crédito'},
  'cajachica': {'bancos': 'Bancos'},
};

String _modLabel(String m) {
  if (m.startsWith('-')) {
    for (final subs in _subModules.values) {
      final l = subs[m.substring(1)];
      if (l != null) return 'sin $l';
    }
    return m;
  }
  return _moduleLabels[m] ?? m;
}

/// Módulos (y sus partes) para marcar en un rol o en un usuario.
Widget _modulePicker(Set<String> sel, void Function(VoidCallback) setS) {
  return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
    Wrap(
      spacing: 6,
      children: [
        for (final e in _moduleLabels.entries)
          FilterChip(
            label: Text(e.value, style: const TextStyle(fontSize: 12)),
            selected: sel.contains(e.key),
            visualDensity: VisualDensity.compact,
            onSelected: (v) => setS(() {
              if (v) {
                sel.add(e.key);
              } else {
                sel.remove(e.key);
                for (final k in (_subModules[e.key]?.keys ?? const <String>[])) {
                  sel.remove('-$k');
                }
              }
            }),
          ),
      ],
    ),
    for (final m in _subModules.entries)
      if (sel.contains(m.key))
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Wrap(spacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
            Text('Dentro de ${_moduleLabels[m.key]}:', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
            for (final sub in m.value.entries)
              FilterChip(
                label: Text(sub.value, style: const TextStyle(fontSize: 12)),
                selected: !sel.contains('-${sub.key}'),
                visualDensity: VisualDensity.compact,
                onSelected: (v) => setS(() => v ? sel.remove('-${sub.key}') : sel.add('-${sub.key}')),
              ),
          ]),
        ),
  ]);
}

/// Administración del personal con acceso (solo el administrador): crear
/// usuarios, cambiar su rol, activarlos/desactivarlos y cambiar su clave.
class StaffUsersScreen extends StatefulWidget {
  /// true: se muestra dentro de Configuración (sin barra ni botón flotante).
  final bool embedded;
  const StaffUsersScreen({super.key, this.embedded = false});

  @override
  State<StaffUsersScreen> createState() => _StaffUsersScreenState();
}

class _StaffUsersScreenState extends State<StaffUsersScreen> {
  List<Map<String, dynamic>> _staff = [];
  List<Seller> _sellers = [];
  List<Map<String, dynamic>> _invites = [];
  Map<String, List<String>> _templates = {};
  Map<String, String> _customRoles = {};
  bool _loading = true;
  String? _error;
  final _search = TextEditingController();
  String? _roleFilter; // null = todos los roles
  bool _onlyActive = false;
  int _page = 0;
  int _pageSize = 15;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Map<String, String> get _roleLabels => {..._baseRoleLabels, ..._customRoles};
  // con el Administrador: solo para nombrar usuarios y crearlos (no es un rol editable)
  Map<String, String> get _allRoleLabels => {..._roleLabels, 'admin': 'Administrador'};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final (staff, sellers, templates, invites) = await (
        SupabaseService.adminListStaff(),
        SupabaseService.getSellers(),
        SupabaseService.adminGetRoleTemplates(),
        SupabaseService.adminListStaffInvites().catchError((_) => <Map<String, dynamic>>[]),
      ).wait;
      if (!mounted) return;
      setState(() {
        _templates = {for (final t in templates) t.role: t.modules};
        _customRoles = {for (final t in templates.where((t) => t.custom)) t.role: t.label ?? 'Rol'};
        _staff = staff;
        _sellers = sellers;
        _invites = invites;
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

  Future<void> _openForm([Map<String, dynamic>? existing]) async {
    final changed = await showDialog<bool>(
      context: context,
      builder: (_) => _StaffFormDialog(existing: existing, sellers: _sellers, roleLabels: _allRoleLabels),
    );
    if (changed == true) _load();
  }

  Future<void> _editRole(String? role) async {
    final isNew = role == null;
    final isCustom = isNew || _customRoles.containsKey(role);
    final selected = {...(isNew ? const <String>[] : (_templates[role] ?? const <String>[]))};
    final nameCtrl = TextEditingController(text: isNew ? '' : (_roleLabels[role] ?? ''));
    final saved = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: Text(isNew ? 'Nuevo rol' : 'Rol ${_roleLabels[role]}'),
          content: SizedBox(
            width: 420,
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (isCustom) ...[
                    TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'Nombre del rol *')),
                    const SizedBox(height: 12),
                  ],
                  Text(
                      isCustom
                          ? 'Los usuarios con este rol ven el panel con estos módulos (al menos uno).'
                          : 'Los usuarios con este rol ven estos módulos del panel, salvo que a un usuario le '
                              'marques otros. Sin ninguno, solo ven su tablero de rol.',
                      style: const TextStyle(fontSize: 12)),
                  const SizedBox(height: 10),
                  _modulePicker(selected, setD),
                ],
              ),
            ),
          ),
          actions: [
            if (!isNew && isCustom)
              TextButton(
                onPressed: () => Navigator.pop(ctx, '__delete__'),
                child: Text('Eliminar rol', style: TextStyle(color: Theme.of(ctx).colorScheme.error)),
              ),
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
            FilledButton(onPressed: () => Navigator.pop(ctx, '__save__'), child: const Text('Guardar')),
          ],
        ),
      ),
    );
    if (saved == null) return;
    try {
      if (saved == '__delete__') {
        await SupabaseService.adminDeleteRole(role!);
      } else if (isNew) {
        await SupabaseService.adminCreateRole(nameCtrl.text.trim(), selected.toList());
      } else {
        await SupabaseService.adminSetRoleTemplate(role, selected.toList());
        if (isCustom && nameCtrl.text.trim().isNotEmpty && nameCtrl.text.trim() != _roleLabels[role]) {
          await SupabaseService.adminRenameRole(role, nameCtrl.text.trim());
        }
      }
      await _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error: $e')));
    }
  }

  Future<void> _changePassword(Map<String, dynamic> u) async {
    final pass = await showAdminPasswordDialog(context, '${u['display_name']}');
    if (pass == null) return;
    try {
      await SupabaseService.adminSetStaffPassword(u['account_id'] as String, pass);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Contraseña actualizada.')));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error: $e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final body = _loading
          ? const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator()))
          : _error != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Text('No se pudo cargar el personal.\n'
                            '¿Ya ejecutaste el SQL "fase8_usuarios_roles"?',
                            textAlign: TextAlign.center),
                        const SizedBox(height: 8),
                        Text(_error!, style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant), textAlign: TextAlign.center),
                        const SizedBox(height: 12),
                        FilledButton(onPressed: _load, child: const Text('Reintentar')),
                      ],
                    ),
                  ),
                )
              : Align(
                  alignment: Alignment.topCenter,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: widget.embedded ? double.infinity : 1100),
                    child: _listOrColumn(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(12),
                          margin: const EdgeInsets.only(bottom: 12),
                          decoration: BoxDecoration(
                            color: cs.primaryContainer.withAlpha(60),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: const Text(
                            'Tú (administrador) ves y puedes hacer todo. Cada usuario de aquí solo ve '
                            'el tablero de su rol: Vendedor crea pedidos, Oficina los aprueba y planifica rutas, '
                            'Almacén los prepara escaneando, Despachador entrega.',
                            style: TextStyle(fontSize: 12.5),
                          ),
                        ),
                        _toolbar(cs),
                        // El dueño de la cuenta: super usuario con acceso total (no se edita aquí).
                        if (_roleFilter == null && _search.text.trim().isEmpty && !_onlyActive)
                        Builder(builder: (_) {
                          final owner = Supabase.instance.client.auth.currentUser;
                          final email = owner?.email ?? '';
                          final meta = owner?.userMetadata ?? const {};
                          final name = (meta['full_name'] ?? meta['name'] ?? '').toString().trim();
                          final shown = name.isNotEmpty
                              ? name
                              : (email.isEmpty ? 'Propietario' : email.split('@').first);
                          return Card(
                            margin: const EdgeInsets.only(bottom: 8),
                            color: cs.primaryContainer.withAlpha(70),
                            child: ListTile(
                              leading: CircleAvatar(
                                backgroundColor: cs.primary,
                                child: const Icon(Icons.shield_rounded, color: Colors.white, size: 20),
                              ),
                              title: Row(
                                children: [
                                  Flexible(child: Text(shown, overflow: TextOverflow.ellipsis)),
                                  const SizedBox(width: 8),
                                  const Text('(tú)', style: TextStyle(fontSize: 12)),
                                ],
                              ),
                              subtitle: Text('Super usuario · $email\nAcceso total a todo el sistema. No se puede desactivar.'),
                              isThreeLine: true,
                              trailing: IconButton(
                                tooltip: 'Poner mi nombre y apellido',
                                icon: const Icon(Icons.edit_outlined, size: 19),
                                onPressed: () => _editOwnName(name),
                              ),
                            ),
                          );
                        }),
                        if (_invites.isNotEmpty) ...[
                          const Padding(
                            padding: EdgeInsets.only(top: 6, bottom: 6),
                            child: Text('Enlaces enviados (todavía no crean su usuario)', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
                          ),
                          for (final i in _invites)
                            Card(
                              margin: const EdgeInsets.only(bottom: 8),
                              child: ListTile(
                                leading: const CircleAvatar(child: Icon(Icons.mark_email_unread_outlined, size: 20)),
                                title: Text('${i['display_name']}'),
                                subtitle: Text('${_allRoleLabels[i['role']] ?? i['role']} · ${i['email']}'),
                                trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                                  IconButton(
                                    tooltip: 'Reenviar el enlace',
                                    icon: const Icon(Icons.send_rounded, size: 20),
                                    onPressed: () async {
                                      try {
                                        await SupabaseService.resendStaffInvite((i['id'] as num).toInt(), companyName: RoleSession.companyName);
                                        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Enlace reenviado a ${i['email']}')));
                                      } catch (e) {
                                        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e'.replaceFirst('Exception: ', ''))));
                                      }
                                    },
                                  ),
                                  IconButton(
                                    tooltip: 'Cancelar el enlace',
                                    icon: Icon(Icons.close_rounded, size: 20, color: cs.error),
                                    onPressed: () async {
                                      await SupabaseService.cancelStaffInvite((i['id'] as num).toInt());
                                      _load();
                                    },
                                  ),
                                ]),
                              ),
                            ),
                        ],
                        _userList(cs),
                      ],
                    ),
                  ),
                );
    if (widget.embedded) return body;
    return Scaffold(
      appBar: AppBar(title: const Text('Usuarios y roles')),
      body: body,
    );
  }

  List<Map<String, dynamic>> get _filteredStaff {
    final q = _search.text.trim().toLowerCase();
    return _staff.where((u) {
      if (_roleFilter != null && u['role'] != _roleFilter) return false;
      if (_onlyActive && !(u['active'] as bool? ?? true)) return false;
      if (q.isEmpty) return true;
      final hay = '${u['display_name']} ${loginLabel(u['email'] as String?)} ${u['email']} ${_allRoleLabels[u['role']] ?? u['role']}'.toLowerCase();
      return hay.contains(q);
    }).toList();
  }

  /// Color de la etiqueta de cada rol (los roles nuevos usan el neutro).
  (Color bg, Color fg) _roleColors(String role) => switch (role) {
        'oficina' => (const Color(0xFFFDE8DA), const Color(0xFFB34A00)),
        'almacen' => (const Color(0xFFE3F4EA), const Color(0xFF1B6B3A)),
        'vendedor' => (const Color(0xFFE6F1FB), const Color(0xFF0C447C)),
        'despachador' => (const Color(0xFFF3E8FD), const Color(0xFF6B2FA0)),
        'admin' => (const Color(0xFFFFE9DA), const Color(0xFFB34A00)),
        _ => (const Color(0xFFFFF3CD), const Color(0xFF7A5B00)),
      };

  /// Buscador, filtros por rol y por estado, y los botones de roles y de nuevo usuario.
  Widget _toolbar(ColorScheme cs) {
    int count(String? role) => _staff.where((u) => role == null || u['role'] == role).length;
    Widget chip(String label, bool on, VoidCallback tap) => InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: tap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: on ? const Color(0xFFFFE9DA) : cs.surface,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: on ? const Color(0xFFFFD2A8) : cs.outlineVariant),
            ),
            child: Text(label, style: TextStyle(fontSize: 13, fontWeight: on ? FontWeight.w700 : FontWeight.w500, color: on ? const Color(0xFFB34A00) : cs.onSurface)),
          ),
        );
    final roleEntries = _allRoleLabels.entries.where((e) => count(e.key) > 0 || e.key != 'admin').toList();
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
        SizedBox(
          width: 300,
          child: TextField(
            controller: _search,
            decoration: InputDecoration(
              isDense: true,
              prefixIcon: const Icon(Icons.search_rounded, size: 20),
              hintText: 'Buscar nombre, usuario o correo',
              suffixIcon: _search.text.isEmpty
                  ? null
                  : IconButton(icon: const Icon(Icons.clear_rounded, size: 18), onPressed: () => setState(() { _search.clear(); _page = 0; })),
            ),
            onChanged: (_) => setState(() => _page = 0),
          ),
        ),
        chip('Todos ${count(null)}', _roleFilter == null, () => setState(() { _roleFilter = null; _page = 0; })),
        for (final e in roleEntries)
          chip('${e.value} ${count(e.key)}', _roleFilter == e.key, () => setState(() { _roleFilter = _roleFilter == e.key ? null : e.key; _page = 0; })),
        chip('Solo activos', _onlyActive, () => setState(() { _onlyActive = !_onlyActive; _page = 0; })),
        OutlinedButton.icon(
          onPressed: _showRolesDialog,
          icon: const Icon(Icons.badge_outlined, size: 18),
          label: const Text('Roles y módulos'),
        ),
        FilledButton.icon(
          onPressed: () => _openForm(),
          icon: const Icon(Icons.person_add_alt_1_rounded, size: 18),
          label: const Text('Nuevo usuario'),
        ),
      ]),
    );
  }

  /// Roles y los módulos de cada uno (antes ocupaban la parte de arriba de la pantalla).
  Future<void> _showRolesDialog() async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Row(children: [
          const Expanded(child: Text('Roles y sus módulos')),
          TextButton.icon(
            onPressed: () {
              Navigator.pop(ctx);
              _editRole(null);
            },
            icon: const Icon(Icons.add_rounded, size: 18),
            label: const Text('Nuevo rol'),
          ),
        ]),
        content: SizedBox(
          width: 520,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              for (final r in _roleLabels.entries)
                ListTile(
                  leading: const Icon(Icons.badge_outlined),
                  title: Text(r.value),
                  subtitle: Text((_templates[r.key] ?? const <String>[]).isEmpty ? 'Solo su tablero de rol' : (_templates[r.key] ?? const <String>[]).map(_modLabel).join(', ')),
                  trailing: const Icon(Icons.edit_outlined, size: 18),
                  onTap: () {
                    Navigator.pop(ctx);
                    _editRole(r.key);
                  },
                ),
            ]),
          ),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cerrar'))],
      ),
    );
  }

  /// Usuarios en una tabla compacta (una línea cada uno) con paginación; en pantalla angosta, una lista de una línea cada uno.
  Widget _userList(ColorScheme cs) {
    final all = _filteredStaff;
    if (all.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(28),
        child: Center(child: Text(_staff.isEmpty ? 'Todavía no hay usuarios creados.' : 'Ningún usuario coincide con la búsqueda o los filtros.', style: TextStyle(color: cs.onSurfaceVariant))),
      );
    }
    final page = PagerBar.clampPage(_page, all.length, _pageSize);
    final items = all.skip(page * _pageSize).take(_pageSize).toList();
    final wide = MediaQuery.of(context).size.width >= 760;

    Widget menu(Map<String, dynamic> u) => PopupMenuButton<String>(
          tooltip: 'Acciones',
          icon: const Icon(Icons.more_horiz_rounded),
          onSelected: (v) {
            if (v == 'edit') _openForm(u);
            if (v == 'pass') _changePassword(u);
          },
          itemBuilder: (_) => const [
            PopupMenuItem(value: 'edit', child: Text('Editar rol / datos')),
            PopupMenuItem(value: 'pass', child: Text('Cambiar contraseña')),
          ],
        );
    Widget badge(String role) {
      final (bg, fg) = _roleColors(role);
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 2),
        decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(7)),
        child: Text(_allRoleLabels[role] ?? role, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: fg)),
      );
    }

    Widget dot(bool active) => Row(mainAxisSize: MainAxisSize.min, children: [
          Container(width: 8, height: 8, decoration: BoxDecoration(shape: BoxShape.circle, color: active ? const Color(0xFF16A34A) : Colors.grey.shade400)),
          const SizedBox(width: 6),
          Text(active ? 'Activo' : 'Desactivado', style: TextStyle(fontSize: 13, color: active ? cs.onSurface : cs.onSurfaceVariant)),
        ]);

    String who(Map<String, dynamic> u) => isNoEmail(u['email'] as String?) ? loginLabel(u['email'] as String?) : '${u['email'] ?? ''}';
    int mods(Map<String, dynamic> u) => ((u['modules'] as List?)?.length ?? 0);
    Widget avatar(Map<String, dynamic> u, bool active) => CircleAvatar(
          radius: 14,
          backgroundColor: active ? cs.primaryContainer : cs.surfaceContainerHighest,
          child: Text(((u['display_name'] as String?) ?? '?').characters.first.toUpperCase(), style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
        );

    final head = TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, letterSpacing: .4, color: cs.onSurfaceVariant);
    final rows = <Widget>[
      if (wide)
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 6, 8),
          child: Row(children: [
            Expanded(flex: 4, child: Text('NOMBRE', style: head)),
            Expanded(flex: 4, child: Text('USUARIO / CORREO', style: head)),
            Expanded(flex: 3, child: Text('ROL', style: head)),
            Expanded(flex: 2, child: Text('PANEL', style: head)),
            Expanded(flex: 3, child: Text('ESTADO', style: head)),
            const SizedBox(width: 48),
          ]),
        ),
      for (final u in items)
        Builder(builder: (_) {
          final active = u['active'] as bool? ?? true;
          final name = u['display_name'] as String? ?? '—';
          final nameStyle = TextStyle(fontWeight: FontWeight.w600, decoration: active ? null : TextDecoration.lineThrough);
          return InkWell(
            onTap: () => _openForm(u),
            child: Container(
              decoration: BoxDecoration(border: Border(top: BorderSide(color: cs.outlineVariant.withAlpha(120)))),
              padding: EdgeInsets.fromLTRB(14, wide ? 8 : 6, 6, wide ? 8 : 6),
              child: wide
                  ? Row(children: [
                      Expanded(flex: 4, child: Row(children: [avatar(u, active), const SizedBox(width: 10), Flexible(child: Text(name, style: nameStyle, overflow: TextOverflow.ellipsis))])),
                      Expanded(flex: 4, child: Text(who(u), style: TextStyle(color: cs.onSurfaceVariant), overflow: TextOverflow.ellipsis)),
                      Expanded(flex: 3, child: Align(alignment: Alignment.centerLeft, child: badge(u['role'] as String? ?? ''))),
                      Expanded(flex: 2, child: Text(mods(u) > 0 ? '${mods(u)} módulos' : '—', style: TextStyle(color: cs.onSurfaceVariant))),
                      Expanded(flex: 3, child: Align(alignment: Alignment.centerLeft, child: dot(active))),
                      menu(u),
                    ])
                  : Row(children: [
                      avatar(u, active),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(name, style: nameStyle, overflow: TextOverflow.ellipsis),
                          Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
                            badge(u['role'] as String? ?? ''),
                            Text(who(u), style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                            if (!active) Text('Desactivado', style: TextStyle(fontSize: 12, color: cs.error)),
                          ]),
                        ]),
                      ),
                      menu(u),
                    ]),
            ),
          );
        }),
    ];
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Card(margin: EdgeInsets.zero, clipBehavior: Clip.antiAlias, child: Column(children: rows)),
      PagerBar(
        total: all.length,
        pageSize: _pageSize,
        page: page,
        itemsLabel: 'Usuarios',
        sizes: const [10, 15, 25, 50],
        onPageSizeChanged: (v) => setState(() {
          _pageSize = v;
          _page = 0;
        }),
        onPageChanged: (pg) => setState(() => _page = pg),
      ),
    ]);
  }

  Future<void> _editOwnName(String current) async {
    final c = TextEditingController(text: current);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Mi nombre y apellido'),
        content: TextField(controller: c, autofocus: true, textCapitalization: TextCapitalization.words, decoration: const InputDecoration(labelText: 'Nombre y apellido', hintText: 'Ej: Edwin Ayuver')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Guardar')),
        ],
      ),
    );
    if (ok != true || c.text.trim().isEmpty) return;
    try {
      await Supabase.instance.client.auth.updateUser(UserAttributes(data: {'full_name': c.text.trim()}));
      if (mounted) setState(() {});
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No se pudo guardar el nombre')));
    }
  }

  Widget _listOrColumn({required List<Widget> children}) => widget.embedded
      ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: children)
      : ListView(padding: const EdgeInsets.fromLTRB(16, 16, 16, 90), children: children);
}

class _StaffFormDialog extends StatefulWidget {
  final Map<String, dynamic>? existing;
  final List<Seller> sellers;
  final Map<String, String> roleLabels;
  const _StaffFormDialog({this.existing, required this.sellers, required this.roleLabels});

  @override
  State<_StaffFormDialog> createState() => _StaffFormDialogState();
}

class _StaffFormDialogState extends State<_StaffFormDialog> {
  final _name = TextEditingController();
  final _last = TextEditingController();
  final _email = TextEditingController();
  final _newEmail = TextEditingController(); // correo que se le agrega a una cuenta con usuario (opcional)
  final _pass = TextEditingController();
  final _pass2 = TextEditingController(); // confirmación de la contraseña
  String _role = 'vendedor';
  int? _sellerId;
  bool _active = true;
  bool _saving = false;
  bool _byLink = false;
  bool _noEmail = false; // usuario sin correo: nombre de usuario + contraseña
  Set<String> _modules = {};

  bool get _isEdit => widget.existing != null;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    if (e != null) {
      final full = (e['display_name'] as String? ?? '').trim();
      final sp = full.indexOf(' ');
      _name.text = sp < 0 ? full : full.substring(0, sp);
      _last.text = sp < 0 ? '' : full.substring(sp + 1).trim();
      final rawEmail = e['email'] as String? ?? '';
      _noEmail = isNoEmail(rawEmail); // al editar, un usuario sin correo se muestra con su nombre de usuario
      _email.text = loginLabel(rawEmail); // "leonardo", no el correo interno leonardo@usuario.diservenca.com
      _role = e['role'] as String? ?? 'vendedor';
      _sellerId = e['seller_id'] as int?;
      _active = e['active'] as bool? ?? true;
      _modules = ((e['modules'] as List?)?.cast<String>() ?? const <String>[]).toSet();
    }
  }

  Future<void> _save() async {
    // contraseña: al crear es obligatoria (salvo por enlace); al editar es opcional (si se escribe, debe confirmarse)
    final needsPass = !_isEdit && (!_byLink || _noEmail);
    final wantsPass = needsPass || (_isEdit && (_pass.text.isNotEmpty || _pass2.text.isNotEmpty));
    final passError = wantsPass ? passwordPairError(_pass.text, _pass2.text) : null;
    if (passError != null && _name.text.trim().isNotEmpty && _last.text.trim().isNotEmpty && (_isEdit || _email.text.trim().isNotEmpty)) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(passError)));
      return;
    }
    if (_name.text.trim().isEmpty || _last.text.trim().isEmpty || (!_isEdit && (_email.text.trim().isEmpty || (!_byLink && _pass.text.length < 8)))) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(_noEmail
              ? 'Completa nombre, apellido, usuario y una contraseña de al menos 8 caracteres.'
              : (_byLink ? 'Completa nombre, apellido y correo.' : 'Completa nombre, apellido, correo y una contraseña de al menos 8 caracteres.'))));
      return;
    }
    setState(() => _saving = true);
    try {
      if (_isEdit) {
        final addEmail = _newEmail.text.trim().toLowerCase();
        if (_noEmail && addEmail.isNotEmpty) {
          if (!RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]{2,}$').hasMatch(addEmail)) {
            setState(() => _saving = false);
            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Escribe un correo válido.')));
            return;
          }
          await SupabaseService.adminUpdateStaffEmail(widget.existing!['account_id'] as String, addEmail);
        }
        final newEmail = _email.text.trim().toLowerCase();
        if (!isNoEmail(widget.existing!['email'] as String?) && newEmail != (widget.existing!['email'] as String? ?? '').toLowerCase()) {
          await SupabaseService.adminUpdateStaffEmail(widget.existing!['account_id'] as String, newEmail);
        }
        if (_pass.text.isNotEmpty) {
          await SupabaseService.adminSetStaffPassword(widget.existing!['account_id'] as String, _pass.text);
        }
        await SupabaseService.adminUpdateStaff(
          accountId: widget.existing!['account_id'] as String,
          role: _role,
          displayName: '${_name.text.trim()} ${_last.text.trim()}',
          sellerId: _role == 'vendedor' || _role == 'admin' ? _sellerId : null,
          active: _active,
          modules: _role == 'admin' || _modules.isEmpty ? null : _modules.toList(),
        );
      } else if (_noEmail) {
        await SupabaseService.adminCreateStaffUsername(
          username: _email.text.trim(),
          password: _pass.text,
          role: _role,
          displayName: '${_name.text.trim()} ${_last.text.trim()}',
          sellerId: _role == 'vendedor' || _role == 'admin' ? _sellerId : null,
          modules: _role == 'admin' || _modules.isEmpty ? null : _modules.toList(),
        );
      } else if (_byLink) {
        final to = await SupabaseService.inviteStaff(
          email: _email.text.trim(),
          displayName: '${_name.text.trim()} ${_last.text.trim()}',
          role: _role,
          sellerId: _role == 'vendedor' || _role == 'admin' ? _sellerId : null,
          modules: _role == 'admin' || _modules.isEmpty ? null : _modules.toList(),
          companyName: RoleSession.companyName,
        );
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Enlace enviado a $to')));
      } else {
        await SupabaseService.adminCreateStaff(
          email: _email.text.trim(),
          password: _pass.text,
          role: _role,
          displayName: '${_name.text.trim()} ${_last.text.trim()}',
          sellerId: _role == 'vendedor' || _role == 'admin' ? _sellerId : null,
          modules: _role == 'admin' || _modules.isEmpty ? null : _modules.toList(),
        );
      }
      if (!mounted) return;
      Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error: $e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(_isEdit ? 'Editar usuario' : 'Nuevo usuario'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(children: [
                Expanded(child: TextField(controller: _name, textCapitalization: TextCapitalization.words, decoration: const InputDecoration(labelText: 'Nombre *'))),
                const SizedBox(width: 10),
                Expanded(child: TextField(controller: _last, textCapitalization: TextCapitalization.words, decoration: const InputDecoration(labelText: 'Apellido *'))),
              ]),
              const SizedBox(height: 10),
              if (!_isEdit)
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: const Text('Usuario sin correo', style: TextStyle(fontSize: 13.5)),
                  subtitle: const Text('Entra con un nombre de usuario y contraseña; no recibe ningún correo', style: TextStyle(fontSize: 12)),
                  value: _noEmail,
                  onChanged: (v) => setState(() {
                    _noEmail = v;
                    if (v) _byLink = false;
                    _email.clear();
                  }),
                ),
              TextField(
                controller: _email,
                readOnly: _isEdit && _noEmail,
                keyboardType: _noEmail ? TextInputType.text : TextInputType.emailAddress,
                autocorrect: !_noEmail,
                decoration: InputDecoration(
                    labelText: _noEmail ? 'Usuario *' : 'Correo *',
                    helperText: _noEmail
                        ? (_isEdit ? 'Con este usuario entra al sistema (no se puede cambiar).' : 'De 3 a 30 caracteres: letras, números, punto, guion o guion bajo. Sin espacios.')
                        : (_isEdit ? 'Con este correo entra al sistema. Si lo cambias, usará el nuevo.' : null),
                    helperMaxLines: 2),
              ),
              if (_isEdit && _noEmail) ...[
                const SizedBox(height: 10),
                TextField(
                  controller: _newEmail,
                  keyboardType: TextInputType.emailAddress,
                  autocorrect: false,
                  decoration: const InputDecoration(
                    labelText: 'Agregar correo (opcional)',
                    helperText: 'Si le agregas un correo, esa persona entra con ese correo y su contraseña, y ya no con el usuario. Después se puede cambiar como cualquier correo.',
                    helperMaxLines: 3,
                  ),
                ),
              ],
              if (!_isEdit) ...[
                if (!_noEmail)
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: const Text('Enviar enlace por correo', style: TextStyle(fontSize: 13.5)),
                  subtitle: const Text('La persona crea su propia contraseña con el enlace', style: TextStyle(fontSize: 12)),
                  value: _byLink,
                  onChanged: (v) => setState(() => _byLink = v),
                ),
                if (!_byLink || _noEmail) PasswordPairFields(pass: _pass, confirm: _pass2, passLabel: 'Contraseña *'),
              ],
              if (_isEdit) ...[
                const SizedBox(height: 14),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(color: Theme.of(context).colorScheme.surfaceContainerHighest.withAlpha(110), borderRadius: BorderRadius.circular(12)),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    const Text('¿Olvidó su contraseña?', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5)),
                    const SizedBox(height: 2),
                    Text('Escribe una nueva y confírmala. Si lo dejas vacío, no cambia. La persona puede cambiarla luego desde su cuenta.',
                        style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant)),
                    const SizedBox(height: 10),
                    PasswordPairFields(pass: _pass, confirm: _pass2, passLabel: 'Nueva contraseña'),
                  ]),
                ),
              ],
              const SizedBox(height: 14),
              DropdownButtonFormField<String>(
                initialValue: _role,
                decoration: const InputDecoration(labelText: 'Rol'),
                items: widget.roleLabels.entries
                    // un usuario que no es administrador no se convierte en administrador editándolo; para eso se crea uno nuevo
                    .where((e) => e.key != 'admin' || !_isEdit || widget.existing!['role'] == 'admin')
                    .map((e) => DropdownMenuItem(value: e.key, child: Text(e.value)))
                    .toList(),
                onChanged: _isEdit && widget.existing!['role'] == 'admin' ? null : (v) => setState(() => _role = v ?? _role),
              ),
              if (_role == 'admin')
                const Padding(
                  padding: EdgeInsets.only(top: 8),
                  child: Text('Administrador: acceso total a todo el sistema, igual que el dueño. Solo un administrador puede crear otros administradores.',
                      style: TextStyle(fontSize: 12)),
                ),
              if (_role == 'vendedor' || _role == 'admin') ...[
                const SizedBox(height: 10),
                DropdownButtonFormField<int?>(
                  initialValue: _sellerId,
                  decoration: InputDecoration(
                    labelText: _role == 'admin' ? 'Vendedor asociado (para su modo vendedor)' : 'Vendedor asociado',
                    helperText: _role == 'admin' ? 'Con una ficha podrá cambiar a modo vendedor y volver, sin cerrar sesión.' : null,
                    helperMaxLines: 2,
                  ),
                  items: [
                    const DropdownMenuItem<int?>(value: null, child: Text('— Ninguno —')),
                    ...widget.sellers.map((s) => DropdownMenuItem<int?>(value: s.id, child: Text(s.name))),
                  ],
                  onChanged: (v) => setState(() => _sellerId = v),
                ),
              ],
              if (_role != 'admin') ...[
              const SizedBox(height: 14),
              const Align(
                alignment: Alignment.centerLeft,
                child: Text('Módulos propios (reemplazan los del rol)',
                    style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
              ),
              const Align(
                alignment: Alignment.centerLeft,
                child: Padding(
                  padding: EdgeInsets.only(top: 2, bottom: 6),
                  child: Text('Sin ninguno marcado, solo ve el tablero de su rol.',
                      style: TextStyle(fontSize: 11.5)),
                ),
              ),
              _modulePicker(_modules, setState),
              ],
              if (_isEdit)
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Activo'),
                  value: _active,
                  onChanged: (v) => setState(() => _active = v),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: _saving ? null : () => Navigator.pop(context, false), child: const Text('Cancelar')),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: _saving
              ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
              : Text(_byLink && !_isEdit ? 'Enviar enlace' : 'Guardar'),
        ),
      ],
    );
  }
}
