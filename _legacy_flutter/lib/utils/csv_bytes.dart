import 'dart:convert';
import 'dart:typed_data';

/// Codifica un CSV (ya armado con `ListToCsvConverter`) para que Excel lo abra siempre separado en
/// columnas. Sin la línea `sep=,`, Excel decide el separador según la configuración regional de
/// Windows: en equipos configurados en español/Latinoamérica suele esperar `;` en vez de `,`, y
/// entonces mete todo el archivo en una sola columna (fue lo que le pasó a Atilio, aunque en el
/// equipo de Edwin -- con otra configuración regional -- se veía bien). El BOM además hace que
/// Excel muestre bien los acentos.
Uint8List csvBytes(String csv) => Uint8List.fromList([
      0xEF, 0xBB, 0xBF, // BOM
      ...utf8.encode('sep=,\r\n'),
      ...utf8.encode(csv),
    ]);
