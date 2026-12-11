import 'dart:typed_data';
import 'package:csv/csv.dart';
import 'package:excel/excel.dart';
import '../models/client.dart';
import 'csv_bytes.dart';

String _estado(Client c) => c.isPending ? 'Por aprobar' : (c.active ? 'Activo' : 'Inactivo');

const _headers = ['Cliente', 'RIF', 'Contacto', 'Zona', 'Vendedor', 'Teléfono', 'Correo', 'Dirección', 'Estado'];

List<String> _row(Client c, Map<int, String> zones, Map<int, String> sellers) => [
      c.name,
      c.rif ?? '',
      c.contactName ?? '',
      c.zoneId == null ? '' : (zones[c.zoneId] ?? ''),
      c.sellerId == null ? '' : (sellers[c.sellerId] ?? ''),
      c.phone ?? '',
      c.email ?? '',
      c.address ?? '',
      _estado(c),
    ];

/// CSV del listado de clientes (con BOM para que Excel muestre bien los acentos).
Uint8List clientsCsvBytes(List<Client> clients, Map<int, String> zones, Map<int, String> sellers) {
  final data = <List<dynamic>>[
    _headers,
    for (final c in clients) _row(c, zones, sellers),
  ];
  final text = const ListToCsvConverter().convert(data);
  return csvBytes(text);
}

/// Excel (.xlsx) del listado de clientes.
Uint8List? clientsXlsxBytes(List<Client> clients, Map<int, String> zones, Map<int, String> sellers, {String filters = ''}) {
  final excel = Excel.createExcel();
  final sheet = excel['Clientes'];
  excel.delete('Sheet1');
  if (filters.isNotEmpty) {
    sheet.appendRow([TextCellValue('Filtros: $filters')]);
    sheet.appendRow([]);
  }
  final head = CellStyle(bold: true, backgroundColorHex: ExcelColor.fromHexString('#FCEBDD'));
  sheet.appendRow([for (final h in _headers) TextCellValue(h)]);
  for (var c = 0; c < _headers.length; c++) {
    sheet.cell(CellIndex.indexByColumnRow(columnIndex: c, rowIndex: sheet.maxRows - 1)).cellStyle = head;
  }
  for (final c in clients) {
    sheet.appendRow([for (final v in _row(c, zones, sellers)) TextCellValue(v)]);
  }
  final widths = [38.0, 16.0, 22.0, 18.0, 20.0, 16.0, 26.0, 50.0, 12.0];
  for (var i = 0; i < widths.length; i++) {
    sheet.setColumnWidth(i, widths[i]);
  }
  final out = excel.encode();
  return out == null ? null : Uint8List.fromList(out);
}
