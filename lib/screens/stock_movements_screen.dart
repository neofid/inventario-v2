import 'package:flutter/material.dart';
import 'package:inventario/models/stock_movement_detail.dart';
import 'package:provider/provider.dart';
import 'package:intl/intl.dart';
import '../providers/currency_provider.dart';
import '../providers/inventory_provider.dart';
import 'delivery_note_screen.dart';
import '../utils/format_utils.dart';
import '../widgets/pager_bar.dart';
import '../widgets/price_text.dart';

class StockMovementsScreen extends StatefulWidget {
  /// true: se muestra como pestaña dentro de Inventario (sin su propia
  /// barra de título).
  final bool embedded;
  const StockMovementsScreen({super.key, this.embedded = false});

  @override
  State<StockMovementsScreen> createState() => _StockMovementsScreenState();
}

class _StockMovementsScreenState extends State<StockMovementsScreen> {
  int _pageSize = 5; // siempre abre en 5
  int _page = 0;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final provider = Provider.of<InventoryProvider>(context, listen: false);
      if (provider.movements.isEmpty) {
        provider.loadStockMovements();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    final content = Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 800),
          child: Consumer<InventoryProvider>(
        builder: (context, provider, child) {
          if (provider.isLoading && provider.movements.isEmpty) {
            return const Center(child: CircularProgressIndicator());
          }

          if (provider.errorMessage != null && provider.movements.isEmpty) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(Icons.error_outline_rounded,
                        size: 48, color: colorScheme.error),
                    const SizedBox(height: 12),
                    Text(provider.errorMessage!,
                        textAlign: TextAlign.center),
                  ],
                ),
              ),
            );
          }

          if (provider.movements.isEmpty) {
            return RefreshIndicator(
              onRefresh: () => provider.loadStockMovements(),
              child: ListView(
                children: [
                  const SizedBox(height: 120),
                  Center(
                    child: Column(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(24),
                          decoration: BoxDecoration(
                            color: colorScheme.primaryContainer.withAlpha(100),
                            shape: BoxShape.circle,
                          ),
                          child: Icon(Icons.history_rounded,
                              size: 48, color: colorScheme.primary),
                        ),
                        const SizedBox(height: 20),
                        Text(
                          'Sin movimientos',
                          style: Theme.of(context)
                              .textTheme
                              .titleLarge
                              ?.copyWith(fontWeight: FontWeight.bold),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          'Los movimientos de stock aparecerán aquí.',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: colorScheme.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            );
          }

          final total = provider.movements.length;
          final page = PagerBar.clampPage(_page, total, _pageSize);
          final paged = provider.movements.skip(page * _pageSize).take(_pageSize).toList();
          return Column(
            children: [
              Expanded(
                child: RefreshIndicator(
                  onRefresh: () => provider.loadStockMovements(),
                  child: ListView.builder(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                    itemCount: paged.length,
                    itemBuilder: (context, index) => _buildMovementTile(context, paged[index]),
                  ),
                ),
              ),
              PagerBar(
                total: total,
                pageSize: _pageSize,
                page: page,
                itemsLabel: 'Movimientos',
                sizes: const [5, 10, 20, 50],
                onPageSizeChanged: (v) => setState(() {
                  _pageSize = v;
                  _page = 0;
                }),
                onPageChanged: (pg) => setState(() => _page = pg),
              ),
            ],
          );
        },
          ),
        ),
      );
    if (widget.embedded) return content;
    return Scaffold(
      appBar: AppBar(title: const Text('Historial')),
      body: content,
    );
  }

  Widget _buildMovementTile(
      BuildContext context, StockMovementDetail movement) {
    final colorScheme = Theme.of(context).colorScheme;
    final isEntry = movement.quantityChange > 0;
    final color = isEntry ? colorScheme.primary : colorScheme.tertiary;
    final quantityText =
        (isEntry ? '+' : '-') + fmtQty(movement.quantityChange.abs());
    final formattedDate =
        DateFormat('dd MMM yyyy, hh:mm a', 'es').format(movement.timestamp);

    return Card(
      margin: const EdgeInsets.symmetric(vertical: 5),
      child: InkWell(
        onTap: !isEntry
            ? () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (context) =>
                        DeliveryNoteScreen(movement: movement),
                  ),
                );
              }
            : null,
        borderRadius: BorderRadius.circular(18),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Icono con fondo
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: color.withAlpha(20),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  isEntry
                      ? Icons.arrow_downward_rounded
                      : Icons.arrow_upward_rounded,
                  color: color,
                  size: 22,
                ),
              ),
              const SizedBox(width: 14),
              // Contenido
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            movement.productName,
                            style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 14,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: color.withAlpha(20),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            quantityText,
                            style: TextStyle(
                              color: color,
                              fontWeight: FontWeight.w800,
                              fontSize: 13,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    // Fecha y detalles
                    Row(
                      children: [
                        Icon(Icons.access_time_rounded,
                            size: 13, color: colorScheme.onSurfaceVariant),
                        const SizedBox(width: 4),
                        Text(
                          formattedDate,
                          style: TextStyle(
                            color: colorScheme.onSurfaceVariant,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                    if (movement.unitPrice != null) ...[
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          Text(
                            '${isEntry ? "Costo" : "Precio"}: ',
                            style: TextStyle(
                              color: colorScheme.onSurfaceVariant,
                              fontSize: 12,
                            ),
                          ),
                          PriceText(
                            formatted: Provider.of<CurrencyProvider>(context, listen: true).format(movement.unitPrice!),
                            style: TextStyle(
                              color: colorScheme.onSurfaceVariant,
                              fontSize: 12,
                            ),
                          ),
                          Text(
                            ' /u',
                            style: TextStyle(
                              color: colorScheme.onSurfaceVariant,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ],
                    if (movement.supplierName != null) ...[
                      const SizedBox(height: 2),
                      Row(
                        children: [
                          Icon(Icons.local_shipping_outlined,
                              size: 12, color: colorScheme.onSurfaceVariant),
                          const SizedBox(width: 4),
                          Text(
                            movement.supplierName!,
                            style: TextStyle(
                              color: colorScheme.onSurfaceVariant,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ],
                    if (movement.clientName != null) ...[
                      const SizedBox(height: 2),
                      Row(
                        children: [
                          Icon(Icons.person_outline_rounded,
                              size: 12, color: colorScheme.onSurfaceVariant),
                          const SizedBox(width: 4),
                          Text(
                            movement.clientName!,
                            style: TextStyle(
                              color: colorScheme.onSurfaceVariant,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ],
                    if (movement.notes != null &&
                        movement.notes!.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        movement.notes!,
                        style: TextStyle(
                          color: colorScheme.onSurfaceVariant,
                          fontSize: 12,
                          fontStyle: FontStyle.italic,
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ],
                ),
              ),
              if (!isEntry) ...[
                const SizedBox(width: 8),
                Icon(Icons.receipt_long_outlined,
                    color: colorScheme.outlineVariant, size: 20),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
