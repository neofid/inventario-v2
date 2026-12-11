import 'package:intl/intl.dart';
/// Ruta planificada para un despachador (get_role_rutas): un conjunto
/// de pedidos/paradas para un día determinado.
class RoleRuta {
  final int id;
  final DateTime fecha;
  final String status;
  final int totalParadas;
  final int paradasEntregadas;
  final int paradasEnRuta; // paradas ya iniciadas (primera parada en amarillo) y sin entregar
  final String? zones; // zona(s) de los clientes de la ruta, p. ej. "San Cristóbal"

  const RoleRuta({
    required this.id,
    required this.fecha,
    required this.status,
    required this.totalParadas,
    required this.paradasEntregadas,
    this.paradasEnRuta = 0,
    this.zones,
  });

  bool get allDone => totalParadas > 0 && paradasEntregadas == totalParadas;

  /// La ruta ya se inició: hay una parada en curso o ya se entregó alguna y faltan otras.
  bool get inProgress => !allDone && (paradasEnRuta > 0 || paradasEntregadas > 0);

  factory RoleRuta.fromJson(Map<String, dynamic> json) {
    return RoleRuta(
      id: json['id'] as int,
      fecha: DateTime.parse(json['fecha'] as String),
      status: json['status'] as String? ?? 'activa',
      totalParadas: (json['total_paradas'] as num?)?.toInt() ?? 0,
      paradasEntregadas: (json['paradas_entregadas'] as num?)?.toInt() ?? 0,
      paradasEnRuta: (json['paradas_en_ruta'] as num?)?.toInt() ?? 0,
      zones: json['zonas'] as String?,
    );
  }
}

/// Una parada (pedido) dentro de una ruta (get_role_ruta_stops).
class RoleRutaStop {
  final int pedidoId;
  final int? stopNumber;
  final String status;
  final String? clientName;
  final String? clientAddress;
  final double? clientLat;
  final double? clientLng;
  final double total;
  final DateTime? deliveredAt;
  final String? deliveryPhotoUrl;
  final String? deliveryReference;
  final String? clientPhone;
  final String? driverName;
  final String? deliverySignatureUrl;
  final String? deliveryReceivedBy;
  final DateTime? removedAt; // se retiró de la ruta (oficina), pero se sigue mostrando en gris
  final String? removedReason;
  final String? addedNote; // nota de oficina al añadir este pedido a una ruta ya planificada

  const RoleRutaStop({
    required this.pedidoId,
    this.stopNumber,
    required this.status,
    this.clientName,
    this.clientAddress,
    this.clientLat,
    this.clientLng,
    required this.total,
    this.deliveredAt,
    this.deliveryPhotoUrl,
    this.deliveryReference,
    this.clientPhone,
    this.driverName,
    this.deliverySignatureUrl,
    this.deliveryReceivedBy,
    this.removedAt,
    this.removedReason,
    this.addedNote,
  });

  bool get isDelivered => status == 'entregado';
  bool get isRemoved => removedAt != null;

  factory RoleRutaStop.fromJson(Map<String, dynamic> json) {
    return RoleRutaStop(
      pedidoId: json['pedido_id'] as int,
      stopNumber: json['stop_number'] as int?,
      status: json['status'] as String? ?? 'listo_despacho',
      clientName: json['client_name'] as String?,
      clientAddress: json['client_address'] as String?,
      clientLat: (json['client_lat'] as num?)?.toDouble(),
      clientLng: (json['client_lng'] as num?)?.toDouble(),
      total: (json['total'] as num?)?.toDouble() ?? 0,
      deliveredAt: json['delivered_at'] == null ? null : DateTime.parse(json['delivered_at'] as String).toLocal(),
      deliveryPhotoUrl: json['delivery_photo_url'] as String?,
      deliveryReference: json['delivery_reference'] as String?,
      clientPhone: json['client_phone'] as String?,
      driverName: json['driver_name'] as String?,
      deliverySignatureUrl: json['delivery_signature_url'] as String?,
      deliveryReceivedBy: json['delivery_received_by'] as String?,
      removedAt: json['removed_at'] == null ? null : DateTime.parse(json['removed_at'] as String).toLocal(),
      removedReason: json['removed_reason'] as String?,
      addedNote: json['added_note'] as String?,
    );
  }
}

/// Ruta vista por Oficina (get_role_rutas_all) — igual que RoleRuta pero
/// con el nombre del despachador asignado.
/// Peso en kg con formato (1.250,5).
String fmtKg(num v) => '${NumberFormat('#,##0.##', 'es').format(v)} kg';

/// Camión (capacidad en kg y despachador que lo maneja). Cada ruta va anclada a un camión.
class RoleTruck {
  final int id;
  final String name;
  final String? plate;
  final String? description;
  final double capacityKg;
  final String? driverAccountId;
  final String? driverName;
  final bool active;
  final bool used; // ya tuvo rutas: no se elimina, solo se inactiva

  const RoleTruck({
    required this.id,
    required this.name,
    this.plate,
    this.description,
    required this.capacityKg,
    this.driverAccountId,
    this.driverName,
    this.active = true,
    this.used = false,
  });

  String get label => (plate ?? '').isEmpty ? name : '$name · $plate';

  factory RoleTruck.fromJson(Map<String, dynamic> json) => RoleTruck(
        id: (json['id'] as num).toInt(),
        name: json['name'] as String? ?? 'Camión',
        plate: json['plate'] as String?,
        description: json['description'] as String?,
        capacityKg: (json['capacity_kg'] as num?)?.toDouble() ?? 0,
        driverAccountId: json['driver_account_id'] as String?,
        driverName: json['driver_name'] as String?,
        active: json['active'] as bool? ?? true,
        used: json['used'] as bool? ?? false,
      );
}

class RoleRutaAdmin {
  final int id;
  final DateTime fecha;
  final String status;
  final String? driverName;
  final int totalParadas;
  final int paradasEntregadas;
  final String? zones; // zona(s) de los clientes de la ruta
  final String? truckName;
  final String? truckPlate;
  final double weightKg; // peso total de la ruta
  final double? capacityKg; // capacidad del camión (null: ruta sin camión)
  final int? truckId;
  final String? driverId;
  final int paradasEnRuta;

  const RoleRutaAdmin({
    required this.id,
    required this.fecha,
    required this.status,
    this.driverName,
    required this.totalParadas,
    required this.paradasEntregadas,
    this.zones,
    this.truckName,
    this.truckPlate,
    this.weightKg = 0,
    this.capacityKg,
    this.truckId,
    this.driverId,
    this.paradasEnRuta = 0,
  });

  bool get allDone => totalParadas > 0 && paradasEntregadas == totalParadas;

  /// 'sin_salir' | 'en_curso' | 'completada'
  String get progress => allDone ? 'completada' : ((paradasEnRuta > 0 || paradasEntregadas > 0) ? 'en_curso' : 'sin_salir');

  factory RoleRutaAdmin.fromJson(Map<String, dynamic> json) {
    return RoleRutaAdmin(
      id: json['id'] as int,
      fecha: DateTime.parse(json['fecha'] as String),
      status: json['status'] as String? ?? 'activa',
      driverName: json['driver_name'] as String?,
      totalParadas: (json['total_paradas'] as num?)?.toInt() ?? 0,
      paradasEntregadas: (json['paradas_entregadas'] as num?)?.toInt() ?? 0,
      zones: json['zonas'] as String?,
      truckName: json['truck_name'] as String?,
      truckPlate: json['truck_plate'] as String?,
      weightKg: (json['weight_kg'] as num?)?.toDouble() ?? 0,
      capacityKg: (json['capacity_kg'] as num?)?.toDouble(),
      truckId: (json['truck_id'] as num?)?.toInt(),
      driverId: json['driver_id'] as String?,
      paradasEnRuta: (json['paradas_en_ruta'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Despachador disponible para asignarle una ruta (get_role_drivers).
class RoleDriver {
  final String accountId;
  final String displayName;

  const RoleDriver({required this.accountId, required this.displayName});

  factory RoleDriver.fromJson(Map<String, dynamic> json) {
    return RoleDriver(
      accountId: json['account_id'] as String,
      displayName: json['display_name'] as String? ?? 'Despachador',
    );
  }
}

/// Almacén de despacho (punto de salida de las rutas).
class RoleWarehouse {
  final int id;
  final String name;
  final String? address;
  final double lat;
  final double lng;
  final bool isDefault;
  final bool active; // inactivo: no se ofrece al planificar rutas
  final bool used; // ya tuvo despachos (rutas): no se puede eliminar, solo inactivar

  const RoleWarehouse({required this.id, required this.name, this.address, required this.lat, required this.lng, required this.isDefault, this.active = true, this.used = false});

  factory RoleWarehouse.fromJson(Map<String, dynamic> json) => RoleWarehouse(
        id: (json['id'] as num).toInt(),
        name: json['name'] as String? ?? 'Almacén',
        address: json['address'] as String?,
        lat: (json['lat'] as num).toDouble(),
        lng: (json['lng'] as num).toDouble(),
        isDefault: json['is_default'] as bool? ?? false,
        active: json['active'] as bool? ?? true,
        used: json['used'] as bool? ?? false,
      );
}

/// Resultado del cálculo de una ruta (función optimize-route): orden, km y minutos por tramo,
/// totales y comparación con el criterio base (vecino más cercano).
class RoutePlan {
  final String method; // 'calles' o 'recta' (si el servicio de calles no respondió)
  final bool exact; // true: se compararon todos los órdenes (óptimo)
  final List<int> order; // pedidos en orden (las paradas sin ubicación van al final)
  final List<RoutePlanStop> stops;
  final List<int> noCoords;
  final double totalKm;
  final int totalMin;
  final double savedKm;
  final int savedMin;
  final Map<String, dynamic> routeInfo; // se guarda en la ruta para mostrarlo después

  const RoutePlan({
    required this.method,
    required this.exact,
    required this.order,
    required this.stops,
    required this.noCoords,
    required this.totalKm,
    required this.totalMin,
    required this.savedKm,
    required this.savedMin,
    required this.routeInfo,
  });

  factory RoutePlan.fromJson(Map<String, dynamic> j) {
    final total = Map<String, dynamic>.from(j['total'] as Map);
    final saved = Map<String, dynamic>.from(j['saved'] as Map);
    return RoutePlan(
      method: j['method'] as String? ?? 'calles',
      exact: j['exact'] as bool? ?? false,
      order: [for (final x in (j['order'] as List)) (x as num).toInt()],
      stops: [for (final x in (j['stops'] as List)) RoutePlanStop.fromJson(Map<String, dynamic>.from(x as Map))],
      noCoords: [for (final x in (j['noCoords'] as List? ?? const [])) (x as num).toInt()],
      totalKm: (total['km'] as num).toDouble(),
      totalMin: (total['min'] as num).toInt(),
      savedKm: (saved['km'] as num).toDouble(),
      savedMin: (saved['min'] as num).toInt(),
      routeInfo: Map<String, dynamic>.from(j['route_info'] as Map),
    );
  }
}

class RoutePlanStop {
  final int pedidoId;
  final String clientName;
  final double km;
  final int min;
  const RoutePlanStop({required this.pedidoId, required this.clientName, required this.km, required this.min});

  factory RoutePlanStop.fromJson(Map<String, dynamic> j) => RoutePlanStop(
        pedidoId: (j['pedido_id'] as num).toInt(),
        clientName: j['client_name'] as String? ?? '',
        km: (j['km'] as num).toDouble(),
        min: (j['min'] as num).toInt(),
      );
}

/// Última ubicación en vivo del camión de una ruta (la reporta el despachador desde su celular).
class RutaPosition {
  final int rutaId;
  final double lat;
  final double lng;
  final double? speed; // m/s
  final double? heading; // grados
  final DateTime updatedAt;

  const RutaPosition({required this.rutaId, required this.lat, required this.lng, this.speed, this.heading, required this.updatedAt});

  factory RutaPosition.fromJson(Map<String, dynamic> json) => RutaPosition(
        rutaId: json['ruta_id'] as int,
        lat: (json['lat'] as num).toDouble(),
        lng: (json['lng'] as num).toDouble(),
        speed: (json['speed'] as num?)?.toDouble(),
        heading: (json['heading'] as num?)?.toDouble(),
        updatedAt: DateTime.parse(json['updated_at'] as String),
      );

  Duration get age => DateTime.now().toUtc().difference(updatedAt.toUtc());

  /// "En vivo" si la señal llegó hace menos de 90 segundos.
  bool get isLive => age.inSeconds < 90;

  String get ageLabel {
    final a = age;
    if (a.inSeconds < 10) return 'ahora';
    if (a.inSeconds < 60) return 'hace ${a.inSeconds} s';
    if (a.inMinutes < 60) return 'hace ${a.inMinutes} min';
    return 'hace ${a.inHours} h';
  }
}
