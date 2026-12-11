import 'dart:async';
import 'package:flutter/material.dart';
import '../widgets/otp_authorizations_card.dart';
import '../utils/safe_pick.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../providers/currency_provider.dart';
import '../providers/inventory_provider.dart';
import '../services/auth_service.dart';
import '../services/backup_service.dart';
import '../services/export_service.dart';
import '../services/supabase_service.dart';
import '../models/cobranza.dart';
import '../utils/notification_helper.dart';
import 'reset_password_screen.dart';
import '../widgets/backup_email_panel.dart';
import 'staff_users_screen.dart';
import '../widgets/ves_rate_schedule.dart';
import '../services/dashboard_access.dart';
import '../utils/face_id_stub.dart' if (dart.library.js_interop) '../utils/face_id_web.dart';

// Labels para ThemeMode
const _themeModeLabels = {
  ThemeMode.system: 'Sistema',
  ThemeMode.light:  'Claro',
  ThemeMode.dark:   'Oscuro',
};
const _themeModeIcons = {
  ThemeMode.system: Icons.brightness_auto_rounded,
  ThemeMode.light:  Icons.light_mode_rounded,
  ThemeMode.dark:   Icons.dark_mode_rounded,
};

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

enum _SaveStatus { idle, saving, saved }

class _SettingsScreenState extends State<SettingsScreen> {
  int _rateEpoch = 0;
  bool _authEnabled = false;
  bool _faceIdOn = false;
  bool _faceIdSupported = false;
  bool _isLoading   = false;

  final _companyNameCtrl = TextEditingController();
  final _companyRifCtrl  = TextEditingController();
  final _displayNameCtrl = TextEditingController();
  final _phoneCtrl       = TextEditingController();
  final _emailCtrl       = TextEditingController();
  final _addressCtrl     = TextEditingController();
  bool _controllersInitialized = false;

  final Map<String, Timer> _debounceTimers = {};
  final Map<String, _SaveStatus> _fieldStatus = {};

  void _autoSave(String key, String value, Future<void> Function(String) onSave) {
    _debounceTimers[key]?.cancel();
    _debounceTimers[key] = Timer(const Duration(milliseconds: 800), () async {
      setState(() => _fieldStatus[key] = _SaveStatus.saving);
      await onSave(value.trim());
      if (!mounted) return;
      setState(() => _fieldStatus[key] = _SaveStatus.saved);
      Timer(const Duration(milliseconds: 1500), () {
        if (!mounted) return;
        setState(() => _fieldStatus[key] = _SaveStatus.idle);
      });
    });
  }

  @override
  void initState() {
    super.initState();
    _loadSettings();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_controllersInitialized) {
      final cp = Provider.of<CurrencyProvider>(context, listen: false);
      _companyNameCtrl.text = cp.companyName;
      _companyRifCtrl.text  = cp.companyRif;
      _displayNameCtrl.text = cp.displayName;
      _phoneCtrl.text       = cp.companyPhone;
      _emailCtrl.text       = cp.companyEmail;
      _addressCtrl.text     = cp.companyAddress;
      _controllersInitialized = true;
    }
  }

  @override
  void dispose() {
    _companyNameCtrl.dispose();
    _companyRifCtrl.dispose();
    _displayNameCtrl.dispose();
    _phoneCtrl.dispose();
    _emailCtrl.dispose();
    _addressCtrl.dispose();
    for (final t in _debounceTimers.values) {
      t.cancel();
    }
    super.dispose();
  }

  Future<void> _toggleFaceId(bool on) async {
    if (!on) {
      await AuthService.setFaceIdCredential(null);
      if (mounted) setState(() => _faceIdOn = false);
      return;
    }
    final id = await faceIdRegister(AuthService.currentUser?.email ?? 'usuario');
    if (!mounted) return;
    if (id == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No se pudo activar Face ID. Inténtalo de nuevo.')));
      return;
    }
    await AuthService.setFaceIdCredential(id);
    if (mounted) setState(() => _faceIdOn = true);
  }

  Future<void> _loadSettings() async {
    final authEnabled = await AuthService.isAuthEnabled();
    final faceCred = await AuthService.getFaceIdCredential();
    final faceOk = await faceIdSupported();
    if (!mounted) return;
    setState(() {
      _authEnabled = authEnabled;
      _faceIdOn = faceCred != null;
      _faceIdSupported = faceOk;
    });
  }


  int _selectedSection = 0;
  int? _mobileSection;

  List<_SettingsSection> _sections(BuildContext context, ColorScheme colorScheme, bool isDark) {
    return [
      _SettingsSection('Mi Empresa', Icons.store_rounded, [
          _buildCompanySection(context),
      ]),
      _SettingsSection('Moneda y Tipo de Cambio', Icons.currency_exchange_rounded, [
          _buildCurrencySection(context),
      ]),
      _SettingsSection('Apariencia', Icons.palette_outlined, [
          _buildThemeSection(context),
          const SizedBox(height: 12),
          _buildAccentColorSection(context),
          const SizedBox(height: 12),
          _buildTextSizeSection(context),
      ]),
      _SettingsSection('Seguridad', Icons.shield_outlined, [
          Card(
            child: Column(
              children: [
                SwitchListTile(
                  title: const Text('Bloqueo con PIN'),
                  subtitle: const Text('Requiere PIN al abrir la app'),
                  secondary: Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: colorScheme.primaryContainer.withAlpha(80),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(Icons.pin_outlined,
                        color: colorScheme.primary, size: 22),
                  ),
                  value: _authEnabled,
                  onChanged: (value) => _toggleAuth(value),
                ),
                if (_authEnabled) ...[
                  Divider(
                      height: 1,
                      indent: 16,
                      endIndent: 16,
                      color: colorScheme.outlineVariant.withAlpha(60)),
                  ListTile(
                    leading: Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: colorScheme.tertiaryContainer.withAlpha(80),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(Icons.edit_outlined,
                          color: colorScheme.tertiary, size: 22),
                    ),
                    title: const Text('Cambiar PIN'),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () => _showChangePinDialog(),
                  ),
                  if (_faceIdSupported) ...[
                    Divider(height: 1, indent: 16, endIndent: 16, color: colorScheme.outlineVariant.withAlpha(60)),
                    SwitchListTile(
                      title: const Text('Desbloquear con Face ID'),
                      subtitle: const Text('Usa Face ID (o la huella) en lugar del PIN; el PIN queda como respaldo'),
                      secondary: Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(color: colorScheme.primaryContainer.withAlpha(80), borderRadius: BorderRadius.circular(10)),
                        child: Icon(Icons.face_rounded, color: colorScheme.primary, size: 22),
                      ),
                      value: _faceIdOn,
                      onChanged: (v) => _toggleFaceId(v),
                    ),
                  ],
                ],
                Divider(
                    height: 1,
                    indent: 16,
                    endIndent: 16,
                    color: colorScheme.outlineVariant.withAlpha(60)),
                ListTile(
                  leading: Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: colorScheme.primaryContainer.withAlpha(80),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(Icons.password_rounded,
                        color: colorScheme.primary, size: 22),
                  ),
                  title: const Text('Cambiar contraseña'),
                  subtitle: const Text('Establecer una nueva contraseña'),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const ResetPasswordScreen()),
                  ),
                ),
                Divider(
                    height: 1,
                    indent: 16,
                    endIndent: 16,
                    color: colorScheme.outlineVariant.withAlpha(60)),
                Builder(builder: (context) {
                  final isDark = Theme.of(context).brightness == Brightness.dark;
                  final errorColor = isDark ? Colors.red.shade200 : colorScheme.error;
                  return ListTile(
                    leading: Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: errorColor.withAlpha(isDark ? 40 : 30),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(Icons.logout_rounded, color: errorColor, size: 22),
                    ),
                    title: Text('Cerrar sesión',
                        style: TextStyle(color: errorColor, fontWeight: FontWeight.w600)),
                    subtitle: const Text('Salir de tu cuenta'),
                    onTap: () => _confirmLogout(),
                  );
                }),
              ],
            ),
          ),
          const SizedBox(height: 12),
          const OtpAuthorizationsCard(),
      ]),
      _SettingsSection('Exportar Datos', Icons.upload_outlined, [
          Card(
            child: Column(
              children: [
                ListTile(
                  leading: Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: Colors.red.withAlpha(20),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(Icons.picture_as_pdf_rounded,
                        color: isDark ? Colors.white : Colors.red, size: 22),
                  ),
                  title: const Text('Exportar Inventario (PDF)'),
                  subtitle: const Text('Reporte completo de productos'),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => _exportProductsPdf(),
                ),
                Divider(
                    height: 1,
                    indent: 16,
                    endIndent: 16,
                    color: colorScheme.outlineVariant.withAlpha(60)),
                ListTile(
                  leading: Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: Colors.green.withAlpha(20),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(Icons.table_chart_outlined,
                        color: isDark ? Colors.white : Colors.green, size: 22),
                  ),
                  title: const Text('Exportar Inventario (CSV)'),
                  subtitle: const Text('Compatible con Excel'),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => _exportProductsCsv(),
                ),
                Divider(
                    height: 1,
                    indent: 16,
                    endIndent: 16,
                    color: colorScheme.outlineVariant.withAlpha(60)),
                ListTile(
                  leading: Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: Colors.orange.withAlpha(20),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(Icons.history_rounded,
                        color: isDark ? Colors.white : Colors.orange, size: 22),
                  ),
                  title: const Text('Exportar Movimientos (PDF)'),
                  subtitle: const Text('Historial de entradas y salidas'),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => _exportMovementsPdf(),
                ),
                Divider(
                    height: 1,
                    indent: 16,
                    endIndent: 16,
                    color: colorScheme.outlineVariant.withAlpha(60)),
                ListTile(
                  leading: Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: Colors.teal.withAlpha(20),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(Icons.table_rows_outlined,
                        color: isDark ? Colors.white : Colors.teal, size: 22),
                  ),
                  title: const Text('Exportar Movimientos (CSV)'),
                  subtitle: const Text('Compatible con Excel'),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => _exportMovementsCsv(),
                ),
              ],
            ),
          ),
      ]),
      _SettingsSection('Respaldo y Restauración', Icons.backup_outlined, [
          Card(
            child: Column(
              children: [
                ListTile(
                  leading: Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: colorScheme.primaryContainer.withAlpha(80),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(Icons.cloud_upload_outlined,
                        color: colorScheme.primary, size: 22),
                  ),
                  title: const Text('Crear Respaldo'),
                  subtitle: const Text('Exportar toda la base de datos'),
                  trailing: _isLoading
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.chevron_right_rounded),
                  onTap: _isLoading ? null : () => _createBackup(),
                ),
                Divider(
                    height: 1,
                    indent: 16,
                    endIndent: 16,
                    color: colorScheme.outlineVariant.withAlpha(60)),
                Builder(builder: (ctx) {
                  final dk = Theme.of(ctx).brightness == Brightness.dark;
                  final ic = dk ? Colors.orange.shade200 : Colors.orange.shade700;
                  return ListTile(
                    leading: Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: ic.withAlpha(dk ? 50 : 30),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(Icons.cloud_download_outlined, color: ic, size: 22),
                    ),
                    title: const Text('Restaurar Respaldo'),
                    subtitle: const Text('Importar desde archivo JSON'),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () => _restoreBackup(),
                  );
                }),
              ],
            ),
          ),
          const SizedBox(height: 16),
          const BackupEmailPanel(),
          const SizedBox(height: 16),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Text(
              'Al restaurar un respaldo se reemplazarán todos los datos actuales.',
              style: TextStyle(
                fontSize: 12,
                color: colorScheme.onSurfaceVariant,
                fontStyle: FontStyle.italic,
              ),
            ),
          ),
      ]),
      _SettingsSection('Usuarios y roles', Icons.groups_outlined, [
          const StaffUsersScreen(embedded: true),
      ]),
    ];
  }

  List<Widget> _footerWidgets(BuildContext context) => [
          const SizedBox(height: 16),
          Center(
            child: Text(
              'v1.0.2',
              style: TextStyle(
                fontSize: 12,
                color: Theme.of(context).colorScheme.onSurfaceVariant.withAlpha(120),
              ),
            ),
          ),
          const SizedBox(height: 8),
      ];

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final all = _sections(context, colorScheme, isDark);
    final sections = all.where((s) => !((s.title == 'Usuarios y roles' || s.title == 'Reglas de crédito') && DashboardAccess.allowed != null)).toList();
    if (_selectedSection >= sections.length) _selectedSection = 0;
    final isWide = MediaQuery.of(context).size.width >= 800;

    Widget content(_SettingsSection s) => Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            // la tabla de usuarios usa todo el ancho disponible; las demás secciones siguen en columna angosta
            constraints: BoxConstraints(maxWidth: s.title == 'Usuarios y roles' ? double.infinity : 720),
            child: ListView(
              padding: const EdgeInsets.all(20),
              children: [
                _buildSectionHeader(context, s.title, s.icon),
                const SizedBox(height: 12),
                ...s.children,
                ..._footerWidgets(context),
              ],
            ),
          ),
        );

    if (isWide) {
      return Scaffold(
        appBar: AppBar(title: const Text('Configuración')),
        body: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: 240,
              child: ListView(
                padding: const EdgeInsets.all(12),
                children: [
                  for (var i = 0; i < sections.length; i++)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 2),
                      child: ListTile(
                        dense: true,
                        selected: i == _selectedSection,
                        selectedTileColor: colorScheme.primaryContainer.withAlpha(90),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                        leading: Icon(sections[i].icon, size: 20),
                        title: Text(sections[i].title,
                            style: TextStyle(fontWeight: i == _selectedSection ? FontWeight.w700 : FontWeight.w500)),
                        onTap: () => setState(() => _selectedSection = i),
                      ),
                    ),
                ],
              ),
            ),
            const VerticalDivider(width: 1),
            Expanded(child: content(sections[_selectedSection])),
          ],
        ),
      );
    }

    final open = _mobileSection != null && _mobileSection! < sections.length ? sections[_mobileSection!] : null;
    return PopScope(
      canPop: open == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) setState(() => _mobileSection = null);
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(open?.title ?? 'Configuración'),
          leading: open == null
              ? null
              : IconButton(
                  icon: const Icon(Icons.arrow_back),
                  onPressed: () => setState(() => _mobileSection = null),
                ),
        ),
        body: open != null
            ? content(open)
            : ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  for (var i = 0; i < sections.length; i++)
                    Card(
                      margin: const EdgeInsets.only(bottom: 8),
                      child: ListTile(
                        leading: Icon(sections[i].icon, color: colorScheme.primary),
                        title: Text(sections[i].title),
                        trailing: const Icon(Icons.chevron_right_rounded),
                        onTap: () => setState(() => _mobileSection = i),
                      ),
                    ),
                ],
              ),
      ),
    );
  }


  Future<void> _confirmLogout() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Row(children: [
          Icon(Icons.logout_rounded, color: Theme.of(ctx).colorScheme.error, size: 22),
          const SizedBox(width: 10),
          const Text('Cerrar sesión'),
        ]),
        content: const Text('¿Seguro que deseas cerrar sesión?'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancelar')),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(
              backgroundColor: Colors.red.shade700,
              foregroundColor: Colors.white,
            ),
            child: const Text('Cerrar sesión'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      Navigator.of(context).popUntil((route) => route.isFirst);
      await AuthService.signOut();
    }
  }

  Widget _buildCompanySection(BuildContext context) {
    final cp = Provider.of<CurrencyProvider>(context);
    final colorScheme = Theme.of(context).colorScheme;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Logo
            Row(
              children: [
                GestureDetector(
                  onTap: () => _uploadLogo(context),
                  child: Container(
                    width: 72,
                    height: 72,
                    decoration: BoxDecoration(
                      color: colorScheme.primaryContainer.withAlpha(80),
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                          color: colorScheme.primary.withAlpha(60), width: 2),
                    ),
                    child: cp.companyLogoUrl != null
                        ? ClipRRect(
                            borderRadius: BorderRadius.circular(14),
                            child: Image.network(
                              cp.companyLogoUrl!,
                              fit: BoxFit.contain,
                              errorBuilder: (_, __, ___) => Icon(
                                  Icons.store_rounded,
                                  size: 36,
                                  color: colorScheme.primary),
                            ),
                          )
                        : Icon(Icons.add_photo_alternate_outlined,
                            size: 32, color: colorScheme.primary),
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Logo de empresa',
                          style: TextStyle(
                              fontWeight: FontWeight.w600,
                              color: colorScheme.onSurface)),
                      const SizedBox(height: 4),
                      Text('Se mostrará en el dashboard\ny en los comprobantes PDF',
                          style: TextStyle(
                              fontSize: 12,
                              color: colorScheme.onSurfaceVariant)),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          OutlinedButton.icon(
                            onPressed: () => _uploadLogo(context),
                            icon: const Icon(Icons.upload_rounded, size: 16),
                            label: Text(cp.companyLogoUrl != null
                                ? 'Cambiar' : 'Subir logo'),
                            style: OutlinedButton.styleFrom(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 12, vertical: 6),
                                textStyle: const TextStyle(fontSize: 12)),
                          ),
                          if (cp.companyLogoUrl != null) ...[
                            const SizedBox(width: 8),
                            OutlinedButton.icon(
                              onPressed: () => cp.setCompanyLogoUrl(null),
                              icon: Icon(Icons.delete_outline_rounded,
                                  size: 16, color: colorScheme.error),
                              label: Text('Quitar',
                                  style: TextStyle(color: colorScheme.error)),
                              style: OutlinedButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 12, vertical: 6),
                                  textStyle: const TextStyle(fontSize: 12),
                                  side: BorderSide(color: colorScheme.error.withAlpha(80))),
                            ),
                          ],
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),

            const SizedBox(height: 18),
            Divider(color: colorScheme.outlineVariant.withAlpha(60)),
            const SizedBox(height: 14),

            // Nombre de empresa
            _buildEditableField(
              context,
              fieldKey: 'companyName',
              readOnly: true,
              controller: _companyNameCtrl,
              label: 'Nombre de empresa',
              hint: 'Ej. Distribuidora El Sol',
              icon: Icons.business_outlined,
              onSave: (v) => cp.setCompanyName(v),
            ),

            const SizedBox(height: 14),

            // RIF
            _buildEditableField(
              context,
              fieldKey: 'companyRif',
              readOnly: true,
              controller: _companyRifCtrl,
              label: 'RIF',
              hint: 'Ej. J-12345678-9',
              icon: Icons.fingerprint_rounded,
              onSave: (v) => cp.setCompanyRif(v),
            ),

            const SizedBox(height: 14),

            // Nombre de usuario
            _buildEditableField(
              context,
              fieldKey: 'displayName',
              readOnly: true,
              controller: _displayNameCtrl,
              label: 'Nombre de usuario',
              hint: 'Tu nombre o alias',
              icon: Icons.person_outline_rounded,
              onSave: (v) => cp.setDisplayName(v),
            ),

            const SizedBox(height: 18),
            Divider(color: colorScheme.outlineVariant.withAlpha(60)),
            const SizedBox(height: 6),
            Row(
              children: [
                Icon(Icons.contact_phone_outlined,
                    size: 16, color: colorScheme.primary),
                const SizedBox(width: 6),
                Text('Información de contacto',
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: colorScheme.primary)),
                const SizedBox(width: 4),
                Text('(opcional)',
                    style: TextStyle(
                        fontSize: 11,
                        color: colorScheme.onSurfaceVariant)),
              ],
            ),
            const SizedBox(height: 12),

            // Teléfono
            _buildContactField(
              context,
              fieldKey: 'phone',
              controller: _phoneCtrl,
              label: 'Teléfono',
              hint: 'Ej. +58 412 000 0000',
              icon: Icons.phone_outlined,
              visible: cp.showPhone,
              onSave: (v) => cp.setCompanyPhone(v),
              onToggle: (v) => cp.setShowPhone(v),
            ),

            const SizedBox(height: 10),

            // Email
            _buildContactField(
              context,
              fieldKey: 'email',
              controller: _emailCtrl,
              label: 'Correo electrónico',
              hint: 'Ej. info@empresa.com',
              icon: Icons.email_outlined,
              visible: cp.showEmail,
              onSave: (v) => cp.setCompanyEmail(v),
              onToggle: (v) => cp.setShowEmail(v),
            ),

            const SizedBox(height: 10),

            // Dirección
            _buildContactField(
              context,
              fieldKey: 'address',
              controller: _addressCtrl,
              label: 'Dirección',
              hint: 'Ej. Av. Principal, Local 5',
              icon: Icons.location_on_outlined,
              visible: cp.showAddress,
              onSave: (v) => cp.setCompanyAddress(v),
              onToggle: (v) => cp.setShowAddress(v),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStatusSuffix(_SaveStatus status, ColorScheme colorScheme) {
    switch (status) {
      case _SaveStatus.saving:
        return const Padding(
          padding: EdgeInsets.all(12),
          child: SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        );
      case _SaveStatus.saved:
        return Icon(Icons.check_circle_rounded,
            color: Colors.green.shade600, size: 20);
      case _SaveStatus.idle:
        return const SizedBox.shrink();
    }
  }

  Widget _buildContactField(
    BuildContext context, {
    required String fieldKey,
    required TextEditingController controller,
    required String label,
    required String hint,
    required IconData icon,
    required bool visible,
    required Future<void> Function(String) onSave,
    required void Function(bool) onToggle,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    final status = _fieldStatus[fieldKey] ?? _SaveStatus.idle;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Tooltip(
          message: visible ? 'Visible en comprobantes' : 'Oculto en comprobantes',
          child: InkWell(
            onTap: () => onToggle(!visible),
            borderRadius: BorderRadius.circular(20),
            child: Padding(
              padding: const EdgeInsets.all(4),
              child: Icon(
                visible ? Icons.visibility_outlined : Icons.visibility_off_outlined,
                size: 20,
                color: visible ? colorScheme.primary : colorScheme.onSurfaceVariant.withAlpha(120),
              ),
            ),
          ),
        ),
        const SizedBox(width: 6),
        Expanded(
          child: TextField(
            controller: controller,
            onChanged: (v) => _autoSave(fieldKey, v, onSave),
            decoration: InputDecoration(
              labelText: label,
              hintText: hint,
              prefixIcon: Icon(icon, size: 20),
              suffixIcon: _buildStatusSuffix(status, colorScheme),
              isDense: true,
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
              contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildEditableField(
    BuildContext context, {
    required String fieldKey,
    required TextEditingController controller,
    required String label,
    required String hint,
    required IconData icon,
    required Future<void> Function(String) onSave,
    bool readOnly = false, // datos que no se deben cambiar desde aquí
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    final status = _fieldStatus[fieldKey] ?? _SaveStatus.idle;
    return TextField(
      controller: controller,
      readOnly: readOnly,
      onChanged: readOnly ? null : (v) => _autoSave(fieldKey, v, onSave),
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        prefixIcon: Icon(icon, size: 20),
        suffixIcon: readOnly ? Tooltip(message: 'Solo lectura', child: Icon(Icons.lock_outline_rounded, size: 18, color: colorScheme.onSurfaceVariant)) : _buildStatusSuffix(status, colorScheme),
        isDense: true,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      ),
    );
  }

  Future<void> _uploadLogo(BuildContext context) async {
    final cp = Provider.of<CurrencyProvider>(context, listen: false);
    final file = await pickImageSafe(source: ImageSource.gallery, maxWidth: 512, maxHeight: 512, imageQuality: 85);
    if (file == null) return;

    try {
      final bytes = await file.readAsBytes();
      final ext = file.name.split('.').last.toLowerCase();
      final userId = Supabase.instance.client.auth.currentUser?.id ?? 'shared';
      final path = '$userId/logo.$ext';

      await Supabase.instance.client.storage
          .from('product-images')
          .uploadBinary(path, bytes,
              fileOptions: FileOptions(upsert: true, contentType: 'image/$ext'));

      final url = Supabase.instance.client.storage
          .from('product-images')
          .getPublicUrl(path);

      await cp.setCompanyLogoUrl(url);

      if (context.mounted) {
        NotificationHelper.showSuccess(context, message: 'Logo actualizado');
      }
    } catch (e) {
      if (context.mounted) {
        NotificationHelper.showError(context, message: 'Error al subir logo: $e');
      }
    }
  }

  Widget _buildThemeSection(BuildContext context) {
    final cp = Provider.of<CurrencyProvider>(context);
    final colorScheme = Theme.of(context).colorScheme;

    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: colorScheme.primaryContainer.withAlpha(80),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(Icons.contrast_rounded,
                      color: colorScheme.primary, size: 22),
                ),
                const SizedBox(width: 12),
                const Text('Tema de la aplicación',
                    style: TextStyle(fontWeight: FontWeight.w600)),
              ],
            ),
            const SizedBox(height: 14),
            Row(
              children: ThemeMode.values.map((mode) {
                final selected = cp.themeMode == mode;
                final color = colorScheme.primary;
                return Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: GestureDetector(
                      onTap: () => cp.setThemeMode(mode),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 200),
                        padding: const EdgeInsets.symmetric(
                            vertical: 12, horizontal: 6),
                        decoration: BoxDecoration(
                          color: selected
                              ? color.withAlpha(25)
                              : colorScheme.surfaceContainerHighest.withAlpha(60),
                          border: Border.all(
                            color: selected ? color : Colors.transparent,
                            width: 2,
                          ),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Column(
                          children: [
                            Icon(
                              _themeModeIcons[mode]!,
                              color: selected
                                  ? color
                                  : colorScheme.onSurfaceVariant,
                              size: 26,
                            ),
                            const SizedBox(height: 6),
                            Text(
                              _themeModeLabels[mode]!,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: selected
                                    ? FontWeight.w700
                                    : FontWeight.normal,
                                color: selected
                                    ? color
                                    : colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              }).toList(),
            ),
          ],
        ),
      ),
    );
  }


  Widget _buildTextSizeSection(BuildContext context) {
    final cp = Provider.of<CurrencyProvider>(context);
    final colorScheme = Theme.of(context).colorScheme;

    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: colorScheme.primaryContainer.withAlpha(80),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(Icons.text_fields_rounded,
                      color: colorScheme.primary, size: 22),
                ),
                const SizedBox(width: 12),
                const Expanded(
                  child: Text('Tamaño de letra',
                      style: TextStyle(fontWeight: FontWeight.w600)),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              'Ajusta el texto (y los espacios) de toda la app en este dispositivo.',
              style: TextStyle(fontSize: 12.5, color: colorScheme.onSurfaceVariant),
            ),
            const SizedBox(height: 14),
            Row(
              children: AppTextSize.values.map((size) {
                final selected = cp.textSize == size;
                return Expanded(
                  child: Padding(
                    padding: EdgeInsets.only(
                        right: size == AppTextSize.values.last ? 0 : 8),
                    child: GestureDetector(
                      onTap: () => cp.setTextSize(size),
                      child: Container(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        decoration: BoxDecoration(
                          color: selected
                              ? colorScheme.primaryContainer.withAlpha(120)
                              : colorScheme.surfaceContainerHighest.withAlpha(80),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: selected ? colorScheme.primary : Colors.transparent,
                            width: 2,
                          ),
                        ),
                        child: Column(
                          children: [
                            Text('Aa',
                                style: TextStyle(
                                  fontSize: 15 + (size.textScale - 1.0) * 30,
                                  fontWeight: FontWeight.w800,
                                  color: selected ? colorScheme.primary : colorScheme.onSurfaceVariant,
                                )),
                            const SizedBox(height: 4),
                            Text(size.label,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                                  color: selected ? colorScheme.primary : colorScheme.onSurfaceVariant,
                                )),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              }).toList(),
            ),
          ],
        ),
      ),
    );
  }

  static const List<Color> _accentColorOptions = [
    Color(0xFFF2600C), // naranja Diservenca (por defecto)
    Color(0xFFFFAE2B), // amarillo-naranja del catálogo
    Color(0xFF262626), // carbón
    Color(0xFF1565C0), // azul
    Color(0xFF0F6E56), // verde azulado
    Color(0xFF854F0B), // ámbar
    Color(0xFF791F1F), // rojo
    Color(0xFF993556), // rosa
    Color(0xFF3C3489), // morado
    Color(0xFF712B13), // coral
    Color(0xFF444441), // gris
    Color(0xFFC4560A), // anaranjado (el de la barra lateral de Diservenca)
  ];

  Widget _buildAccentColorSection(BuildContext context) {
    final cp = Provider.of<CurrencyProvider>(context);
    final colorScheme = Theme.of(context).colorScheme;
    final selected = cp.accentColor;

    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: colorScheme.primaryContainer.withAlpha(80),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(Icons.color_lens_outlined,
                      color: colorScheme.primary, size: 22),
                ),
                const SizedBox(width: 12),
                const Expanded(
                  child: Text('Color de acento',
                      style: TextStyle(fontWeight: FontWeight.w600)),
                ),
                if (selected != null)
                  TextButton(
                    onPressed: () => cp.setAccentColor(null),
                    child: const Text('Restablecer'),
                  ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              'Elige un color y la app lo usa en botones, resaltados y tarjetas.',
              style: TextStyle(fontSize: 12.5, color: colorScheme.onSurfaceVariant),
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                ..._accentColorOptions.map((color) {
                  // sin color elegido, el naranja de Diservenca (el predeterminado) se ve marcado
                  final isSelected = (selected ?? const Color(0xFFF2600C)).toARGB32() == color.toARGB32();
                  return GestureDetector(
                    onTap: () => cp.setAccentColor(color),
                    child: Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: color,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: isSelected ? colorScheme.onSurface : Colors.transparent,
                          width: 2.5,
                        ),
                      ),
                      alignment: Alignment.center,
                      child: isSelected
                          ? const Icon(Icons.check_rounded, color: Colors.white, size: 20)
                          : null,
                    ),
                  );
                }),
                GestureDetector(
                  onTap: () => _pickCustomAccentColor(context, cp),
                  child: Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: const SweepGradient(colors: [
                        Colors.red,
                        Colors.yellow,
                        Colors.green,
                        Colors.blue,
                        Colors.purple,
                        Colors.red,
                      ]),
                      border: Border.all(color: colorScheme.outlineVariant),
                    ),
                    alignment: Alignment.center,
                    child: const Icon(Icons.add_rounded, color: Colors.white, size: 20),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _pickCustomAccentColor(BuildContext context, CurrencyProvider cp) async {
    Color tempColor = cp.accentColor ?? _accentColorOptions.first;
    final picked = await showDialog<Color>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: const Text('Color personalizado'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 60,
                  height: 60,
                  margin: const EdgeInsets.only(bottom: 16),
                  decoration: BoxDecoration(color: tempColor, shape: BoxShape.circle),
                ),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    for (final hue in [0, 30, 60, 120, 160, 200, 240, 280, 320])
                      GestureDetector(
                        onTap: () => setD(() =>
                            tempColor = HSVColor.fromAHSV(1, hue.toDouble(), 0.65, 0.55).toColor()),
                        child: Container(
                          width: 32,
                          height: 32,
                          decoration: BoxDecoration(
                            color: HSVColor.fromAHSV(1, hue.toDouble(), 0.65, 0.55).toColor(),
                            shape: BoxShape.circle,
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, tempColor),
              child: const Text('Usar este color'),
            ),
          ],
        ),
      ),
    );
    if (picked != null) await cp.setAccentColor(picked);
  }

  Widget _buildCurrencySection(BuildContext context) {
    final cp = Provider.of<CurrencyProvider>(context);
    final colorScheme = Theme.of(context).colorScheme;

    final isDark = Theme.of(context).brightness == Brightness.dark;
    final currencies = [
      (AppCurrency.usd, '\$', 'Dólar (USD)', isDark ? Colors.green.shade200 : Colors.green),
      (AppCurrency.cop, '\$', 'Peso Colombiano (COP)', isDark ? Colors.amber.shade200 : Colors.amber.shade700),
      (AppCurrency.ves, 'Bs.', 'Bolívar (VES)', isDark ? Colors.red.shade200 : Colors.red.shade600),
    ];

    return Card(
      child: Column(
        children: [
          // Selector de moneda
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: colorScheme.primaryContainer.withAlpha(80),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(Icons.paid_outlined,
                      color: colorScheme.primary, size: 22),
                ),
                const SizedBox(width: 12),
                const Text('Moneda activa',
                    style: TextStyle(fontWeight: FontWeight.w600)),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
            child: Row(
              children: currencies.map((entry) {
                final (cur, sym, label, color) = entry;
                final selected = cp.currency == cur;
                return Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: GestureDetector(
                      onTap: () => cp.setCurrency(cur),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 200),
                        padding: const EdgeInsets.symmetric(
                            vertical: 10, horizontal: 6),
                        decoration: BoxDecoration(
                          color: selected
                              ? color.withAlpha(30)
                              : colorScheme.surfaceContainerHighest
                                  .withAlpha(60),
                          border: Border.all(
                            color: selected ? color : Colors.transparent,
                            width: 2,
                          ),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Column(
                          children: [
                            Text(sym,
                                style: TextStyle(
                                    fontSize: 20,
                                    fontWeight: FontWeight.w900,
                                    color: selected
                                        ? color
                                        : colorScheme.onSurfaceVariant)),
                            const SizedBox(height: 4),
                            Text(
                              cur.name.toUpperCase(),
                              style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: selected
                                      ? color
                                      : colorScheme.onSurfaceVariant),
                            ),
                            Text(
                              label.split(' ').first,
                              style: TextStyle(
                                  fontSize: 9,
                                  color: colorScheme.onSurfaceVariant),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              }).toList(),
            ),
          ),

          // Tasas de cambio
          if (cp.currency != AppCurrency.usd) ...[
            Divider(
                height: 1,
                indent: 16,
                endIndent: 16,
                color: colorScheme.outlineVariant.withAlpha(60)),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
              child: Row(
                children: [
                  Icon(Icons.swap_horiz_rounded,
                      size: 16, color: colorScheme.onSurfaceVariant),
                  const SizedBox(width: 6),
                  Text('Tasas de cambio (por 1 USD)',
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: colorScheme.onSurfaceVariant)),
                ],
              ),
            ),
          ],
          if (cp.currency == AppCurrency.cop || true) ...[
            _buildRateTile(
              context,
              label: 'COP / USD',
              subtitle: '1 USD = ${cp.copRate.toStringAsFixed(0)} COP',
              color: Colors.amber.shade700,
              currentValue: cp.copRate,
              enabled: cp.currency == AppCurrency.cop,
              onSave: (v) => cp.setCopRate(v),
            ),
          ],
          if (cp.currency == AppCurrency.ves || true) ...[
            _buildRateTile(
              context,
              label: 'VES / USD',
              subtitle: '1 USD = ${cp.vesRate.toStringAsFixed(2)} Bs.',
              color: Colors.red.shade600,
              currentValue: cp.vesRate,
              enabled: cp.currency == AppCurrency.ves,
              onSave: (v) => cp.setVesRate(v),
            ),
          ],
          _BinanceRateTile(key: ValueKey(_rateEpoch), onUse: (v) => cp.setVesRate(v)),
          if (DashboardAccess.allowed == null)
            VesRateSchedule(onSaved: () => setState(() => _rateEpoch++)),

          // Vista previa
          Divider(
              height: 1,
              indent: 16,
              endIndent: 16,
              color: colorScheme.outlineVariant.withAlpha(60)),
          Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.preview_rounded,
                    size: 15, color: colorScheme.onSurfaceVariant),
                const SizedBox(width: 6),
                Text('Vista previa: ',
                    style: TextStyle(
                        fontSize: 12, color: colorScheme.onSurfaceVariant)),
                Text(cp.format(1.0),
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: colorScheme.primary)),
                Text('  •  ', style: TextStyle(color: colorScheme.outlineVariant)),
                Text(cp.format(1250.5),
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: colorScheme.primary)),
                Text('  •  ', style: TextStyle(color: colorScheme.outlineVariant)),
                Text(cp.format(99999.0),
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: colorScheme.primary)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRateTile(
    BuildContext context, {
    required String label,
    required String subtitle,
    required Color color,
    required double currentValue,
    required bool enabled,
    required void Function(double) onSave,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final displayColor = isDark ? color.withAlpha(255).withRed((color.red + 80).clamp(0, 255)).withGreen((color.green + 60).clamp(0, 255)).withBlue((color.blue + 60).clamp(0, 255)) : color;
    return ListTile(
      dense: true,
      enabled: enabled,
      leading: Container(
        padding: const EdgeInsets.all(7),
        decoration: BoxDecoration(
          color: color.withAlpha(enabled ? (isDark ? 60 : 30) : 15),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Text(
          label.split(' ').first,
          style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w800,
              color: enabled ? (isDark ? Colors.white : color) : color.withAlpha(100)),
        ),
      ),
      title: Text(label,
          style: TextStyle(
              fontWeight: FontWeight.w600,
              color: enabled ? null : colorScheme.onSurfaceVariant.withAlpha(120))),
      subtitle: Text(subtitle,
          style: TextStyle(
              fontSize: 12,
              color: enabled ? displayColor : colorScheme.onSurfaceVariant.withAlpha(80))),
      trailing: enabled
          ? IconButton(
              icon: Icon(Icons.edit_rounded, size: 18, color: displayColor),
              tooltip: 'Editar tasa',
              onPressed: () => _showRateDialog(context, label, currentValue, onSave, suffix: label.startsWith('VES') ? 'Bs.' : label.split(' / ').first),
            )
          : Icon(Icons.lock_outline_rounded,
              size: 16, color: colorScheme.onSurfaceVariant.withAlpha(80)),
    );
  }

  void _showRateDialog(BuildContext context, String label, double current,
      void Function(double) onSave, {String? suffix}) {
    final ctrl = TextEditingController(text: current.toStringAsFixed(2));
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Tasa $label'),
        content: TextField(
          controller: ctrl,
          keyboardType:
              const TextInputType.numberWithOptions(decimal: true),
          inputFormatters: [
            FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
          ],
          decoration: InputDecoration(
            labelText: '1 USD =',
            suffixText: suffix ?? label.split(' / ').last,
          ),
          autofocus: true,
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancelar')),
          FilledButton(
            onPressed: () {
              final v = double.tryParse(ctrl.text);
              if (v != null && v > 0) {
                onSave(v);
                Navigator.pop(ctx);
              }
            },
            child: const Text('Guardar'),
          ),
        ],
      ),
    );
  }

  Widget _buildSectionHeader(
      BuildContext context, String title, IconData icon) {
    return Row(
      children: [
        Icon(icon, size: 20, color: Theme.of(context).colorScheme.primary),
        const SizedBox(width: 8),
        Text(
          title,
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w700,
            color: Theme.of(context).colorScheme.primary,
            letterSpacing: 0.3,
          ),
        ),
      ],
    );
  }

  Future<void> _toggleAuth(bool enable) async {
    if (enable) {
      // Mostrar diálogo para crear PIN
      _showCreatePinDialog();
    } else {
      // Desactivar auth
      await AuthService.clearAuth();
      setState(() {
        _authEnabled = false;
      });
    }
  }

  void _showCreatePinDialog() {
    final pinController = TextEditingController();
    final confirmController = TextEditingController();

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.primaryContainer,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(Icons.pin_outlined,
                  color: Theme.of(context).colorScheme.primary, size: 20),
            ),
            const SizedBox(width: 12),
            const Text('Crear PIN'),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: pinController,
              decoration: const InputDecoration(
                labelText: 'PIN (4 dígitos)',
                hintText: '••••',
              ),
              keyboardType: TextInputType.number,
              maxLength: 4,
              obscureText: true,
            ),
            const SizedBox(height: 8),
            TextField(
              controller: confirmController,
              decoration: const InputDecoration(
                labelText: 'Confirmar PIN',
                hintText: '••••',
              ),
              keyboardType: TextInputType.number,
              maxLength: 4,
              obscureText: true,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () async {
              if (pinController.text.length != 4) {
                NotificationHelper.showError(context, message: 'El PIN debe tener 4 dígitos');
                return;
              }
              if (pinController.text != confirmController.text) {
                NotificationHelper.showError(context, message: 'Los PINs no coinciden');
                return;
              }
              await AuthService.setPin(pinController.text);
              await AuthService.setAuthEnabled(true);
              if (!ctx.mounted) return;
              Navigator.pop(ctx);
              setState(() => _authEnabled = true);
              if (!mounted) return;
              NotificationHelper.showSuccess(context, message: 'PIN configurado correctamente');
            },
            child: const Text('Guardar'),
          ),
        ],
      ),
    );
  }

  void _showChangePinDialog() {
    final currentController = TextEditingController();
    final newController = TextEditingController();

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Cambiar PIN'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: currentController,
              decoration: const InputDecoration(labelText: 'PIN actual'),
              keyboardType: TextInputType.number,
              maxLength: 4,
              obscureText: true,
            ),
            const SizedBox(height: 8),
            TextField(
              controller: newController,
              decoration: const InputDecoration(labelText: 'Nuevo PIN'),
              keyboardType: TextInputType.number,
              maxLength: 4,
              obscureText: true,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () async {
              final isValid =
                  await AuthService.verifyPin(currentController.text);
              if (!isValid) {
                if (!ctx.mounted) return;
                NotificationHelper.showError(ctx, message: 'PIN actual incorrecto');
                return;
              }
              if (newController.text.length != 4) {
                if (!ctx.mounted) return;
                NotificationHelper.showError(ctx, message: 'El nuevo PIN debe tener 4 dígitos');
                return;
              }
              await AuthService.setPin(newController.text);
              if (!ctx.mounted) return;
              Navigator.pop(ctx);
              if (!mounted) return;
              NotificationHelper.showSuccess(context, message: 'PIN actualizado');
            },
            child: const Text('Cambiar'),
          ),
        ],
      ),
    );
  }

  Future<void> _exportProductsPdf() async {
    final provider = Provider.of<InventoryProvider>(context, listen: false);
    await ExportService.exportProductsPdf(provider.products);
  }

  Future<void> _exportProductsCsv() async {
    final provider = Provider.of<InventoryProvider>(context, listen: false);
    await ExportService.exportProductsCsv(provider.products);
  }

  Future<void> _exportMovementsPdf() async {
    final provider = Provider.of<InventoryProvider>(context, listen: false);
    if (provider.movements.isEmpty) {
      await provider.loadStockMovements();
    }
    await ExportService.exportMovementsPdf(provider.movements);
  }

  Future<void> _exportMovementsCsv() async {
    final provider = Provider.of<InventoryProvider>(context, listen: false);
    if (provider.movements.isEmpty) {
      await provider.loadStockMovements();
    }
    await ExportService.exportMovementsCsv(provider.movements);
  }

  Future<void> _createBackup() async {
    setState(() => _isLoading = true);
    final success = await BackupService.createBackup();
    setState(() => _isLoading = false);

    if (!mounted) return;
    if (success) {
      NotificationHelper.showSuccess(context, message: 'Respaldo creado exitosamente');
    } else {
      NotificationHelper.showError(context, message: 'Error al crear respaldo');
    }
  }

  Future<void> _restoreBackup() async {
    // Confirmar antes de restaurar
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Row(
          children: [
            Icon(Icons.warning_amber_rounded,
                color: Theme.of(context).colorScheme.error),
            const SizedBox(width: 10),
            const Text('Restaurar Respaldo'),
          ],
        ),
        content: const Text(
            'Esta acción reemplazará TODOS los datos actuales con los del respaldo. ¿Deseas continuar?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            child: const Text('Restaurar'),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    setState(() => _isLoading = true);
    final result = await BackupService.restoreBackup();
    setState(() => _isLoading = false);

    if (!mounted) return;

    if (result.startsWith('Restauración exitosa')) {
      NotificationHelper.showSuccess(context, message: result);
    } else {
      NotificationHelper.showError(context, message: result);
    }

    // Recargar datos
    if (result.startsWith('Restauración exitosa')) {
      final provider =
          Provider.of<InventoryProvider>(context, listen: false);
      await provider.loadProducts();
      await provider.loadStockMovements();
    }
  }
}


class _SettingsSection {
  final String title;
  final IconData icon;
  final List<Widget> children;
  const _SettingsSection(this.title, this.icon, this.children);
}

/// Tasa Binance P2P USDT/VES (la misma que usa la cobranza), con opción de usarla como tasa VES.
class _BinanceRateTile extends StatefulWidget {
  final void Function(double) onUse;
  const _BinanceRateTile({super.key, required this.onUse});

  @override
  State<_BinanceRateTile> createState() => _BinanceRateTileState();
}

class _BinanceRateTileState extends State<_BinanceRateTile> {
  CobranzaRates? _rates;
  bool _loading = true;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final r = await SupabaseService.getCobranzaRates();
      if (!mounted) return;
      setState(() {
        _rates = r;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _failed = true;
        _loading = false;
      });
    }
  }

  String _ago(DateTime t) {
    final m = DateTime.now().difference(t).inMinutes;
    if (m < 1) return 'hace un momento';
    if (m < 60) return 'hace $m min';
    return 'hace ${m ~/ 60} h';
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    const color = Color(0xFFF0B90B); // amarillo Binance
    final ves = _rates?.ves;
    final String subtitle;
    if (_loading) {
      subtitle = 'Consultando…';
    } else if (_failed || ves == null) {
      subtitle = 'No se pudo obtener la tasa';
    } else {
      final at = _rates?.vesFetchedAt;
      final src = _rates?.vesSource ?? '';
      final note = src.contains('(') ? src.substring(src.indexOf('(')) : (src.contains('fija') ? '(tasa fija)' : '');
      subtitle = '1 USDT = ${ves.toStringAsFixed(2)} Bs.${at == null || src.contains('fija') ? '' : '  ·  ${_ago(at)}'}${note.isEmpty ? '' : '  $note'}';
    }
    return ListTile(
      dense: true,
      leading: Container(
        padding: const EdgeInsets.all(7),
        decoration: BoxDecoration(color: color.withAlpha(40), borderRadius: BorderRadius.circular(10)),
        child: const Icon(Icons.currency_bitcoin_rounded, size: 18, color: color),
      ),
      title: const Text('Binance USDT / VES', style: TextStyle(fontWeight: FontWeight.w600)),
      subtitle: Text(subtitle, style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (ves != null)
            TextButton(
              onPressed: () {
                widget.onUse(ves);
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text('Tasa VES actualizada a ${ves.toStringAsFixed(2)}')),
                );
              },
              child: const Text('Usar'),
            ),
          IconButton(
            tooltip: 'Actualizar',
            icon: _loading
                ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.refresh_rounded, size: 20),
            onPressed: _loading ? null : _load,
          ),
        ],
      ),
    );
  }
}
