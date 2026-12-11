import 'package:flutter/material.dart';
import '../models/seller.dart';
import '../models/zone.dart';
import '../services/role_session.dart';
import '../services/supabase_service.dart';
import '../utils/notification_helper.dart';
import '../widgets/esc_dialog.dart';

final _emailRe = RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]{2,}$');

class SellerListScreen extends StatefulWidget {
  const SellerListScreen({super.key});

  @override
  State<SellerListScreen> createState() => _SellerListScreenState();
}

class _SellerListScreenState extends State<SellerListScreen> {
  List<Seller> _sellers = [];
  List<Zone> _zones = [];
  Map<int, List<int>> _sellerZones = {};
  List<Map<String, dynamic>> _staff = [];
  List<Map<String, dynamic>> _invites = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<List<T>> _soft<T>(Future<List<T>> f) async {
    try {
      return await f;
    } catch (_) {
      return <T>[]; // quien no es administrador no ve usuarios ni invitaciones
    }
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final (sellers, zones, sz, staff, invites) = await (
      SupabaseService.getSellers(),
      _soft(SupabaseService.getZones()),
      SupabaseService.getSellerZones().catchError((_) => <int, List<int>>{}),
      _soft(SupabaseService.adminListStaff()),
      _soft(SupabaseService.adminListStaffInvites()),
    ).wait;
    if (!mounted) return;
    setState(() {
      _sellers = sellers;
      _zones = zones;
      _sellerZones = sz;
      _staff = staff;
      _invites = invites;
      _loading = false;
    });
  }

  Map<String, dynamic>? _userOf(Seller s) => _staff.where((u) => u['seller_id'] == s.id && u['role'] == 'vendedor').firstOrNull;
  Map<String, dynamic>? _inviteOf(Seller s) => _invites.where((i) => i['seller_id'] == s.id).firstOrNull;

  Future<void> _showEditDialog(BuildContext context, {Seller? seller}) async {
    final res = await showEscDialog<_SellerResult>(
      context: context,
      builder: (_) => _SellerDialog(
        seller: seller,
        zones: _zones,
        zoneIds: seller?.id == null ? const [] : (_sellerZones[seller!.id] ?? const []),
        user: seller == null ? null : _userOf(seller),
        invite: seller == null ? null : _inviteOf(seller),
      ),
    );
    if (res == null) return;
    try {
      final int id;
      if (seller == null) {
        final created = await SupabaseService.insertSeller(Seller(name: res.name, phone: res.phone, email: res.email));
        id = created.id!;
      } else {
        id = seller.id!;
        await SupabaseService.updateSeller(Seller(id: id, name: res.name, phone: res.phone, email: res.email, active: res.active));
      }
      await SupabaseService.setSellerZones(id, res.zoneIds);
      if (res.sendInvite && res.email != null) {
        try {
          await SupabaseService.inviteStaff(email: res.email!, displayName: res.name, role: 'vendedor', sellerId: id, companyName: RoleSession.companyName);
          if (mounted) NotificationHelper.showSuccess(context, message: 'Enlace enviado a ${res.email}');
        } catch (e) {
          if (mounted) NotificationHelper.showError(context, message: '$e'.replaceFirst('Exception: ', ''));
        }
      }
    } catch (e) {
      if (mounted) NotificationHelper.showError(context, message: 'No se pudo guardar: $e');
    }
    _load();
  }

  Future<void> _delete(Seller seller) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Eliminar vendedor'),
        content: Text('¿Eliminar a "${seller.name}"? Las ventas ya registradas conservarán su nombre.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
                backgroundColor: Theme.of(ctx).colorScheme.error,
                foregroundColor: Theme.of(ctx).colorScheme.onError),
            child: const Text('Eliminar'),
          ),
        ],
      ),
    );
    if (confirm == true && seller.id != null) {
      await SupabaseService.deleteSeller(seller.id!);
      if (mounted) NotificationHelper.showSuccess(context, message: 'Vendedor eliminado');
      _load();
    }
  }

  String _subtitle(Seller s) {
    final zoneNames = [for (final z in _zones) if ((_sellerZones[s.id] ?? const []).contains(z.id)) z.name];
    final parts = <String>[
      if (s.phone?.isNotEmpty == true) s.phone!,
      if (s.email?.isNotEmpty == true) s.email!,
      if (zoneNames.isNotEmpty) 'Zonas: ${zoneNames.join(', ')}',
    ];
    if (parts.isEmpty) parts.add(s.active ? 'Activo' : 'Inactivo');
    return parts.join('  ·  ');
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Vendedores')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _showEditDialog(context),
        icon: const Icon(Icons.add_rounded),
        label: const Text('Nuevo'),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _sellers.isEmpty
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.badge_outlined, size: 64, color: cs.onSurfaceVariant.withAlpha(120)),
                      const SizedBox(height: 12),
                      Text('No hay vendedores registrados', style: TextStyle(color: cs.onSurfaceVariant)),
                    ],
                  ),
                )
              : RefreshIndicator(
                  onRefresh: _load,
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 800),
                      child: ListView.builder(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 80),
                        itemCount: _sellers.length,
                        itemBuilder: (context, i) {
                          final s = _sellers[i];
                          final user = _userOf(s);
                          final invite = _inviteOf(s);
                          return Card(
                            margin: const EdgeInsets.only(bottom: 8),
                            child: ListTile(
                              leading: CircleAvatar(
                                backgroundColor: s.active ? cs.primaryContainer : cs.surfaceContainerHighest,
                                child: Text(
                                  s.name.isNotEmpty ? s.name[0].toUpperCase() : '?',
                                  style: TextStyle(color: s.active ? cs.onPrimaryContainer : cs.onSurfaceVariant, fontWeight: FontWeight.w700),
                                ),
                              ),
                              title: Text(s.name, style: TextStyle(fontWeight: FontWeight.w600, color: s.active ? null : cs.onSurfaceVariant)),
                              subtitle: Text(_subtitle(s), maxLines: 2, overflow: TextOverflow.ellipsis),
                              onTap: () => _showEditDialog(context, seller: s),
                              trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                                if (user != null)
                                  const Tooltip(message: 'Tiene usuario en el sistema', child: Icon(Icons.verified_user_outlined, size: 20, color: Color(0xFF2E7D32)))
                                else if (invite != null)
                                  const Tooltip(message: 'Enlace enviado: todavía no crea su usuario', child: Icon(Icons.mark_email_unread_outlined, size: 20, color: Color(0xFFB45309))),
                                IconButton(icon: Icon(Icons.delete_outline_rounded, color: cs.error), onPressed: () => _delete(s)),
                              ]),
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                ),
    );
  }
}

class _SellerResult {
  final String name;
  final String? phone;
  final String? email;
  final bool active;
  final List<int> zoneIds;
  final bool sendInvite;
  const _SellerResult(this.name, this.phone, this.email, this.active, this.zoneIds, this.sendInvite);
}

/// Datos del vendedor: contacto, zonas (varias) y su usuario en el sistema (rol vendedor), con enlace por correo para crearlo.
class _SellerDialog extends StatefulWidget {
  final Seller? seller;
  final List<Zone> zones;
  final List<int> zoneIds;
  final Map<String, dynamic>? user;
  final Map<String, dynamic>? invite;
  const _SellerDialog({this.seller, required this.zones, required this.zoneIds, this.user, this.invite});

  @override
  State<_SellerDialog> createState() => _SellerDialogState();
}

class _SellerDialogState extends State<_SellerDialog> {
  late final _name = TextEditingController(text: widget.seller?.name ?? '');
  late final _phone = TextEditingController(text: widget.seller?.phone ?? '');
  late final _email = TextEditingController(text: widget.seller?.email ?? (widget.user?['email'] as String? ?? ''));
  late bool _active = widget.seller?.active ?? true;
  late final Set<int> _zoneIds = {...widget.zoneIds};
  late List<Zone> _zones = [...widget.zones];
  bool _sendInvite = false;

  @override
  void dispose() {
    _name.dispose();
    _phone.dispose();
    _email.dispose();
    super.dispose();
  }

  bool get _emailOk => _emailRe.hasMatch(_email.text.trim());

  Future<void> _newZone() async {
    final c = TextEditingController();
    final name = await showEscDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Nueva zona'),
        content: TextField(controller: c, autofocus: true, textCapitalization: TextCapitalization.words, decoration: const InputDecoration(labelText: 'Nombre de la zona'), onSubmitted: (v) => Navigator.pop(ctx, v)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('Agregar')),
        ],
      ),
    );
    if (name == null || name.trim().isEmpty) return;
    final z = await SupabaseService.createZone(name.trim());
    if (z == null || !mounted) return;
    setState(() {
      if (!_zones.any((e) => e.id == z.id)) _zones = [..._zones, z]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      _zoneIds.add(z.id);
    });
  }

  void _ok() {
    final name = _name.text.trim();
    if (name.isEmpty) return;
    final email = _email.text.trim();
    Navigator.pop(
      context,
      _SellerResult(name, _phone.text.trim().isEmpty ? null : _phone.text.trim(), email.isEmpty ? null : email, _active, _zoneIds.toList(), _sendInvite && _emailOk && widget.user == null),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final user = widget.user;
    final invite = widget.invite;
    final canInvite = user == null;
    return AlertDialog(
      title: Text(widget.seller == null ? 'Nuevo vendedor' : 'Editar vendedor'),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            TextField(controller: _name, autofocus: true, textCapitalization: TextCapitalization.words, decoration: const InputDecoration(labelText: 'Nombre *'), onChanged: (_) => setState(() {})),
            const SizedBox(height: 12),
            TextField(controller: _phone, keyboardType: TextInputType.phone, decoration: const InputDecoration(labelText: 'Teléfono (opcional)')),
            const SizedBox(height: 12),
            TextField(controller: _email, keyboardType: TextInputType.emailAddress, decoration: const InputDecoration(labelText: 'Correo electrónico (opcional)'), onChanged: (_) => setState(() {})),
            const SizedBox(height: 16),
            Row(children: [
              const Expanded(child: Text('Zonas', style: TextStyle(fontWeight: FontWeight.w700))),
              TextButton.icon(onPressed: _newZone, icon: const Icon(Icons.add_rounded, size: 18), label: const Text('Zona')),
            ]),
            if (_zones.isEmpty)
              Text('Todavía no hay zonas. Agrega la primera.', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant))
            else
              Wrap(spacing: 6, runSpacing: 0, children: [
                for (final z in _zones)
                  FilterChip(
                    label: Text(z.name, style: const TextStyle(fontSize: 12.5)),
                    selected: _zoneIds.contains(z.id),
                    visualDensity: VisualDensity.compact,
                    onSelected: (v) => setState(() => v ? _zoneIds.add(z.id) : _zoneIds.remove(z.id)),
                  ),
              ]),
            const SizedBox(height: 14),
            const Text('Usuario del sistema', style: TextStyle(fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(color: cs.surfaceContainerHighest.withAlpha(90), borderRadius: BorderRadius.circular(10)),
              child: user != null
                  ? Row(children: [
                      const Icon(Icons.verified_user_outlined, size: 18, color: Color(0xFF2E7D32)),
                      const SizedBox(width: 8),
                      Expanded(child: Text('${user['email']}  ·  Rol: Vendedor', style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600))),
                    ])
                  : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('Sin usuario · Rol: Vendedor', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: cs.onSurfaceVariant)),
                      if (invite != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text('Enlace enviado a ${invite['email']}: todavía no crea su usuario.', style: const TextStyle(fontSize: 12, color: Color(0xFFB45309))),
                        ),
                    ]),
            ),
            if (canInvite)
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: Text(invite == null ? 'Enviar enlace para crear su usuario' : 'Reenviar enlace para crear su usuario', style: const TextStyle(fontSize: 13.5)),
                subtitle: Text(_emailOk ? 'Llega a ${_email.text.trim()}' : 'Escribe su correo electrónico para poder enviarlo', style: const TextStyle(fontSize: 12)),
                value: _sendInvite && _emailOk,
                onChanged: _emailOk ? (v) => setState(() => _sendInvite = v) : null,
              ),
            if (widget.seller != null)
              SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Activo'), value: _active, onChanged: (v) => setState(() => _active = v)),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancelar')),
        ElevatedButton(onPressed: _name.text.trim().isEmpty ? null : _ok, child: const Text('Guardar')),
      ],
    );
  }
}
