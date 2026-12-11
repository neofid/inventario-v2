import 'dart:async';
import 'package:flutter/material.dart';
import '../services/offline_store.dart';
import '../services/offline_actions.dart';

const _amber = Color(0xFFD97706);
const _amberText = Color(0xFF92400E);
const _amberBg = Color(0xFFFFF4DC);

String _hhmm(DateTime d) {
  final h = d.hour % 12 == 0 ? 12 : d.hour % 12;
  return '$h:${d.minute.toString().padLeft(2, '0')} ${d.hour >= 12 ? 'p. m.' : 'a. m.'}';
}

String _when(DateTime d) {
  final n = DateTime.now();
  final today = d.year == n.year && d.month == n.month && d.day == n.day;
  return today ? _hhmm(d) : '${d.day}/${d.month} ${_hhmm(d)}';
}

/// Franja delgada del vendedor: una sola línea, y solo cuando no hay señal o hay algo por enviar.
/// Al terminar de sincronizar muestra unos segundos "Sincronizado". Al tocarla se abre el panel de notificaciones.
class OfflineBanner extends StatefulWidget {
  const OfflineBanner({super.key});

  @override
  State<OfflineBanner> createState() => _OfflineBannerState();
}

class _OfflineBannerState extends State<OfflineBanner> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    AppNotifications.instance.load();
    // la franja verde de "Sincronizado" se quita sola
    _tick = Timer.periodic(const Duration(seconds: 2), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pending = PendingPedidos.instance;
    final acts = PendingActions.instance;
    return ListenableBuilder(
      listenable: Listenable.merge([OfflineStore.offline, pending, acts, AppNotifications.instance]),
      builder: (context, _) {
        final offline = OfflineStore.offline.value;
        final n = pending.count + acts.count;
        final syncing = pending.syncing || acts.syncing;
        final errors = [...pending.items.where((p) => p.error != null), ...acts.items.where((a) => a.error != null)].length;
        final ok = AppNotifications.instance.recentOk();

        late final IconData icon;
        late final String text;
        late final Color fg;
        late final Color bg;
        if (errors > 0) {
          icon = Icons.error_outline_rounded;
          text = '$errors ${errors == 1 ? 'envío no se pudo hacer' : 'envíos no se pudieron hacer'} · revisa';
          fg = const Color(0xFF991B1B);
          bg = const Color(0xFFFFE9E9);
        } else if (n > 0) {
          icon = syncing ? Icons.sync_rounded : (offline ? Icons.cloud_off_rounded : Icons.schedule_send_rounded);
          text = syncing ? 'Enviando $n…' : '${offline ? 'Sin conexión · ' : ''}$n por enviar';
          fg = _amberText;
          bg = _amberBg;
        } else if (offline) {
          icon = Icons.cloud_off_rounded;
          text = 'Sin conexión · datos guardados';
          fg = _amberText;
          bg = _amberBg;
        } else if (ok != null) {
          icon = Icons.check_circle_outline_rounded;
          text = 'Sincronizado · ${ok.title}';
          fg = const Color(0xFF14532D);
          bg = const Color(0xFFE8F7EC);
        } else {
          return const SizedBox.shrink();
        }
        return Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
          child: InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () => showNotificationsPanel(context),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(8)),
              child: Row(children: [
                Icon(icon, size: 15, color: fg),
                const SizedBox(width: 6),
                Expanded(child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: fg))),
                Text('Ver', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: fg)),
              ]),
            ),
          ),
        );
      },
    );
  }
}

/// Despachador: mientras se descargan sus rutas para poder trabajar sin señal, se ve el avance real
/// (en vez de dejarlo adivinar si ya terminó o se quedó a medias).
class DespachadorSyncBanner extends StatelessWidget {
  const DespachadorSyncBanner({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder(
      valueListenable: OfflineStore.warmProgress,
      builder: (context, status, _) {
        if (status == null) return const SizedBox.shrink();
        final pct = status.total == 0 ? 1.0 : status.done / status.total;
        return Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(color: _amberBg, borderRadius: BorderRadius.circular(8)),
            child: Row(children: [
              SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2.5, value: pct, color: _amber)),
              const SizedBox(width: 8),
              Expanded(
                child: Text('Descargando tus rutas para trabajar sin señal · ${(pct * 100).round()}%',
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: _amberText)),
              ),
            ]),
          ),
        );
      },
    );
  }
}

/// Panel de notificaciones: estado de la conexión, lo que está por enviar y lo ya sincronizado.
Future<void> showPendingPedidosSheet(BuildContext context) => showNotificationsPanel(context);

Future<void> showNotificationsPanel(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
    builder: (ctx) => ListenableBuilder(
      listenable: Listenable.merge([PendingPedidos.instance, PendingActions.instance, AppNotifications.instance, OfflineStore.offline, OfflineStore.lastSync]),
      builder: (ctx, _) {
        final cs = Theme.of(ctx).colorScheme;
        final peds = PendingPedidos.instance.items;
        final acts = PendingActions.instance.items;
        final notes = AppNotifications.instance.items;
        final offline = OfflineStore.offline.value;
        final last = OfflineStore.lastSync.value;
        final busy = PendingPedidos.instance.syncing || PendingActions.instance.syncing;
        final pendingCount = peds.length + acts.length;

        Widget row(IconData icon, Color color, String title, String sub, {Widget? trailing}) => Container(
              padding: const EdgeInsets.symmetric(vertical: 8),
              decoration: BoxDecoration(border: Border(top: BorderSide(color: cs.outlineVariant.withAlpha(120)))),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Padding(padding: const EdgeInsets.only(top: 2), child: Icon(icon, size: 18, color: color)),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(title, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
                    if (sub.isNotEmpty) Text(sub, style: TextStyle(fontSize: 12, color: color == cs.error ? cs.error : cs.onSurfaceVariant)),
                  ]),
                ),
                if (trailing != null) trailing,
              ]),
            );

        Future<void> confirmDelete(String what, Future<void> Function() go) async {
          final ok = await showDialog<bool>(
            context: ctx,
            builder: (d) => AlertDialog(
              title: const Text('Eliminar'),
              content: Text('Todavía no se envió: $what. Si lo eliminas, se pierde. ¿Continuar?'),
              actions: [
                TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancelar')),
                FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Eliminar')),
              ],
            ),
          );
          if (ok == true) await go();
        }

        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.8),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  const Expanded(child: Text('Notificaciones', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 17))),
                  TextButton.icon(
                    onPressed: busy
                        ? null
                        : () {
                            PendingPedidos.instance.sync();
                            PendingActions.instance.sync();
                          },
                    icon: Icon(busy ? Icons.sync_rounded : Icons.send_rounded, size: 16),
                    label: Text(busy ? 'Enviando…' : 'Enviar ahora'),
                  ),
                ]),
                const SizedBox(height: 4),
                if (offline)
                  Container(
                    width: double.infinity,
                    margin: const EdgeInsets.only(bottom: 6),
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(color: _amberBg, borderRadius: BorderRadius.circular(10)),
                    child: Row(children: [
                      const Icon(Icons.cloud_off_rounded, size: 18, color: _amber),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text('Sin conexión. Trabajas con datos guardados${last == null ? '' : ' (${_when(last)})'}. Todo se enviará solo al volver la señal.',
                            style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: _amberText)),
                      ),
                    ]),
                  )
                else
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Row(children: [
                      const Icon(Icons.wifi_rounded, size: 16, color: Color(0xFF16A34A)),
                      const SizedBox(width: 6),
                      Text(pendingCount == 0 ? 'Con conexión · todo al día' : 'Con conexión · enviando lo pendiente', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
                    ]),
                  ),
                Flexible(
                  child: ListView(shrinkWrap: true, children: [
                    for (final a in acts)
                      row(a.error == null ? Icons.schedule_rounded : Icons.error_outline_rounded, a.error == null ? _amber : cs.error, a.label,
                          '${a.error == null ? 'Pendiente de enviar' : 'No se pudo enviar: ${a.error}'} · ${_when(a.createdAt)}',
                          trailing: IconButton(
                            tooltip: 'Eliminar',
                            visualDensity: VisualDensity.compact,
                            icon: const Icon(Icons.delete_outline_rounded, size: 20),
                            onPressed: () => confirmDelete(a.label, () => PendingActions.instance.remove(a.ref)),
                          )),
                    for (final p in peds)
                      row(p.error == null ? Icons.schedule_rounded : Icons.error_outline_rounded, p.error == null ? _amber : cs.error, 'Pedido de ${p.clientName}',
                          '${p.error == null ? 'Pendiente de enviar' : 'No se pudo enviar: ${p.error}'} · ${_when(p.createdAt)}\n'
                          '${[for (final i in p.items) '• ${i['quantity']} × ${i['product_name'] ?? i['product_sku'] ?? 'Producto'}'].join('\n')}'
                          '${(p.notes ?? '').isEmpty ? '' : '\nNota: ${p.notes}'}\nTotal \$${p.total.toStringAsFixed(2)}',
                          trailing: IconButton(
                            tooltip: 'Eliminar este pedido',
                            visualDensity: VisualDensity.compact,
                            icon: const Icon(Icons.delete_outline_rounded, size: 20),
                            onPressed: () => confirmDelete('el pedido de ${p.clientName}', () => PendingPedidos.instance.remove(p.ref)),
                          )),
                    for (final n in notes)
                      row(
                        n.kind == 'ok' ? Icons.check_circle_outline_rounded : (n.kind == 'price' ? Icons.warning_amber_rounded : Icons.error_outline_rounded),
                        n.kind == 'ok' ? const Color(0xFF16A34A) : (n.kind == 'price' ? const Color(0xFFB45309) : cs.error),
                        n.title,
                        '${n.sub.isEmpty ? '' : '${n.sub} · '}${_when(n.at)}',
                      ),
                    if (pendingCount == 0 && notes.isEmpty)
                      const Padding(padding: EdgeInsets.symmetric(vertical: 24), child: Center(child: Text('No hay nada pendiente ni avisos recientes.'))),
                  ]),
                ),
              ]),
            ),
          ),
        );
      },
    ),
  );
}
