import 'package:flutter/material.dart';
import 'financial_summary_screen.dart';
import 'fx_gain_loss_screen.dart';
import 'sales_trend_screen.dart';
import 'cash_flow_screen.dart';
import 'payment_methods_screen.dart';
import 'overdue_accounts_screen.dart';
import 'returns_report_screen.dart';
import 'sales_by_seller_screen.dart';
import 'sales_report_screen.dart';
import 'balance_general_screen.dart';
import 'cobros_relacion_screen.dart';

class ReportsHomeScreen extends StatelessWidget {
  const ReportsHomeScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final tiles = <_ReportTile>[
      _ReportTile(
        icon: Icons.point_of_sale_rounded,
        label: 'Reporte de ventas',
        subtitle: 'Hoy, ayer, filtros, gráficos y detalle',
        bg: const Color(0xFFFBE6D6),
        fg: const Color(0xFFC4560A),
        builder: (_) => const SalesReportScreen(),
      ),
      _ReportTile(
        icon: Icons.account_balance_outlined,
        label: 'Balance General',
        subtitle: 'Activos, pasivos y patrimonio',
        bg: const Color(0xFFE6F1FB),
        fg: const Color(0xFF185FA5),
        builder: (_) => const BalanceGeneralScreen(),
      ),
      _ReportTile(
        icon: Icons.pie_chart_outline_rounded,
        label: 'Resumen financiero',
        subtitle: 'Caja y Bancos: ingresos, egresos y saldos del mes',
        bg: const Color(0xFFE6F1FB),
        fg: const Color(0xFF185FA5),
        builder: (_) => const FinancialSummaryScreen(),
      ),
      _ReportTile(
        icon: Icons.currency_exchange_rounded,
        label: 'Diferencial cambiario',
        subtitle: 'Ganancia o pérdida real en Bs y en pesos',
        bg: const Color(0xFFFAEEDA),
        fg: const Color(0xFF854F0B),
        builder: (_) => const FxGainLossScreen(),
      ),
      _ReportTile(
        icon: Icons.show_chart_rounded,
        label: 'Tendencia de ventas',
        subtitle: 'Ingresos y ganancia por día',
        bg: const Color(0xFFE6F1FB),
        fg: const Color(0xFF185FA5),
        builder: (_) => const SalesTrendScreen(),
      ),
      _ReportTile(
        icon: Icons.account_balance_wallet_outlined,
        label: 'Flujo de caja',
        subtitle: 'Cobros y pagos del período',
        bg: const Color(0xFFFAEEDA),
        fg: const Color(0xFF854F0B),
        builder: (_) => const CashFlowScreen(),
      ),
      _ReportTile(
        icon: Icons.credit_card_outlined,
        label: 'Métodos de pago',
        subtitle: 'Contado vs. crédito',
        bg: const Color(0xFFEAF3DE),
        fg: const Color(0xFF3B6D11),
        builder: (_) => const PaymentMethodsScreen(),
      ),
      _ReportTile(
        icon: Icons.badge_outlined,
        label: 'Ventas por Vendedor',
        subtitle: 'Total y pedidos por cada vendedor',
        bg: const Color(0xFFFBE6D6),
        fg: const Color(0xFFC4560A),
        builder: (_) => const SalesBySellerScreen(),
      ),
      _ReportTile(
        icon: Icons.warning_amber_rounded,
        label: 'Cuentas vencidas',
        subtitle: 'Clientes y proveedores atrasados',
        bg: const Color(0xFFFBEAF0),
        fg: const Color(0xFF993556),
        builder: (_) => const OverdueAccountsScreen(),
      ),
      _ReportTile(
        icon: Icons.undo_rounded,
        label: 'Devoluciones',
        subtitle: 'Por producto y cliente',
        bg: const Color(0xFFEEEDFE),
        fg: const Color(0xFF534AB7),
        builder: (_) => const ReturnsReportScreen(),
      ),
      _ReportTile(
        icon: Icons.receipt_long_outlined,
        label: 'Relación de cobros',
        subtitle: 'Lo que pagó cada cliente, por fecha',
        bg: const Color(0xFFEAF3DE),
        fg: const Color(0xFF3B6D11),
        builder: (_) => const CobrosRelacionScreen(),
      ),
    ];

    return Scaffold(
      appBar: AppBar(title: const Text('Reportes')),
      body: GridView.builder(
        padding: const EdgeInsets.all(20),
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 380,
          mainAxisSpacing: 12,
          crossAxisSpacing: 12,
          childAspectRatio: 1.6,
        ),
        itemCount: tiles.length,
        itemBuilder: (context, index) {
          final tile = tiles[index];
          return _ReportCard(tile: tile);
        },
      ),
    );
  }
}

class _ReportTile {
  final IconData icon;
  final String label;
  final String subtitle;
  final Color bg;
  final Color fg;
  final WidgetBuilder builder;

  _ReportTile({
    required this.icon,
    required this.label,
    required this.subtitle,
    required this.bg,
    required this.fg,
    required this.builder,
  });
}

class _ReportCard extends StatelessWidget {
  final _ReportTile tile;
  const _ReportCard({required this.tile});

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: EdgeInsets.zero,
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: () => Navigator.push(
          context,
          MaterialPageRoute(builder: tile.builder),
        ),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: tile.bg,
                  borderRadius: BorderRadius.circular(12),
                ),
                alignment: Alignment.center,
                child: Icon(tile.icon, color: tile.fg, size: 22),
              ),
              const SizedBox(height: 12),
              Text(
                tile.label,
                style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
              ),
              const SizedBox(height: 3),
              Text(
                tile.subtitle,
                style: TextStyle(
                  fontSize: 11.5,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
