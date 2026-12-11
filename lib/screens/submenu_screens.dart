import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter/material.dart';
import '../widgets/credit_rules_section.dart';
import '../widgets/trucks_manager.dart';
import '../widgets/warehouses_manager.dart';
import 'oficina_plan_ruta_screen.dart';
import 'oficina_rutas_screen.dart';

/// Pantallas de los submenús del menú lateral (antes vivían dentro de Pedidos y Configuración).

/// Pedidos → Rutas: lista de rutas con su mapa y paradas, y acceso a planificar una nueva.
class RutasScreen extends StatefulWidget {
  const RutasScreen({super.key});

  @override
  State<RutasScreen> createState() => _RutasScreenState();
}

class _RutasScreenState extends State<RutasScreen> {
  int _version = 0; // al terminar de planificar, el panel se vuelve a crear para recargar
  bool _planning = false; // el formulario de planificación se muestra aquí mismo
  int? _cols; // rutas a la vez a lo ancho (null = automático); se recuerda en este navegador

  @override
  void initState() {
    super.initState();
    SharedPreferences.getInstance().then((p) {
      final v = p.getInt('rutas_cols') ?? 0;
      if (mounted && v > 0) setState(() => _cols = v);
    }).catchError((_) {});
  }

  Future<void> _setCols(int v) async {
    setState(() => _cols = v == 0 ? null : v);
    try {
      (await SharedPreferences.getInstance()).setInt('rutas_cols', v);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Rutas'),
        actions: [
          if (!_planning)
            PopupMenuButton<int>(
              tooltip: 'Cuántas rutas ver a la vez',
              initialValue: _cols ?? 0,
              onSelected: _setCols,
              itemBuilder: (_) => const [
                PopupMenuItem(value: 0, child: Text('Automático (según el ancho)')),
                PopupMenuItem(value: 1, child: Text('1 ruta (mapa grande)')),
                PopupMenuItem(value: 2, child: Text('2 rutas')),
                PopupMenuItem(value: 3, child: Text('3 rutas')),
                PopupMenuItem(value: 4, child: Text('4 rutas')),
              ],
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  const Icon(Icons.view_column_outlined, size: 18),
                  const SizedBox(width: 6),
                  Text(_cols == null ? 'Ver: auto' : 'Ver: $_cols', style: const TextStyle(fontWeight: FontWeight.w600)),
                  const Icon(Icons.arrow_drop_down_rounded, size: 20),
                ]),
              ),
            ),
          TextButton.icon(
            icon: Icon(_planning ? Icons.close_rounded : Icons.add_road_rounded, size: 18),
            label: Text(_planning ? 'Cancelar' : 'Planificar ruta'),
            onPressed: () => setState(() => _planning = !_planning),
          ),
        ],
      ),
      body: _planning
          ? OficinaPlanRutaScreen(
              embedded: true,
              onDone: (_) => setState(() {
                _planning = false;
                _version++;
              }),
            )
          : OficinaRutasPanel(key: ValueKey(_version), columns: _cols), // ocupa todo el ancho: las rutas se acomodan en columnas
    );
  }
}

/// Pedidos → Almacenes: almacenes de despacho (origen de las rutas).
class AlmacenesScreen extends StatelessWidget {
  const AlmacenesScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Almacenes de despacho')),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: const SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(16, 20, 16, 24),
            child: WarehousesManager(embedded: true),
          ),
        ),
      ),
    );
  }
}

/// Clientes → Reglas de crédito.
class ReglasCreditoScreen extends StatelessWidget {
  const ReglasCreditoScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Reglas de crédito')),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: const SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(16, 20, 16, 24),
            child: CreditRulesSection(),
          ),
        ),
      ),
    );
  }
}

/// Pedidos → Camiones: capacidad en kg y despachador de cada camión.
class CamionesScreen extends StatelessWidget {
  const CamionesScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Camiones')),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: const SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(16, 20, 16, 24),
            child: TrucksManager(),
          ),
        ),
      ),
    );
  }
}

/// Pedidos → Despachadores: qué camión maneja cada despachador.
class DespachadoresScreen extends StatelessWidget {
  const DespachadoresScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Despachadores')),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: const SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(16, 20, 16, 24),
            child: DriversManager(),
          ),
        ),
      ),
    );
  }
}
