import '../models/client.dart';
import '../models/product.dart';
import '../models/seller.dart';

/// Comparaciones aproximadas para cargar ventas desde un archivo: los códigos de cliente y producto del archivo no son los de la app,
/// así que se comparan RIF, SKU y nombres. Nada se asigna sin que la persona lo vea y lo pueda cambiar.

String _plain(String s) {
  const from = 'áàäâãéèëêíìïîóòöôõúùüûñÁÀÄÂÃÉÈËÊÍÌÏÎÓÒÖÔÕÚÙÜÛÑ';
  const to = 'aaaaaeeeeiiiiooooouuuunAAAAAEEEEIIIIOOOOOUUUUN';
  final b = StringBuffer();
  for (final r in s.runes) {
    final ch = String.fromCharCode(r);
    final i = from.indexOf(ch);
    b.write(i >= 0 ? to[i] : ch);
  }
  return b.toString().toLowerCase();
}

/// Solo letras y números, en minúsculas (para comparar códigos como "RS-15W40 4L" con "rs15w404l").
String compact(String s) => _plain(s).replaceAll(RegExp(r'[^a-z0-9]'), '');

Set<String> _tokens(String s) => _plain(s).replaceAll(RegExp(r'[^a-z0-9 ]'), ' ').split(RegExp(r'\s+')).where((t) => t.length > 1).toSet();

/// Parecido entre dos textos (0 a 1) por las palabras que comparten.
double nameSim(String a, String b) {
  final x = _tokens(a), y = _tokens(b);
  if (x.isEmpty || y.isEmpty) return 0;
  final common = x.intersection(y).length;
  return 2 * common / (x.length + y.length);
}

class Scored<T> {
  final T item;
  final double score;
  const Scored(this.item, this.score);
}

/// Los productos que más se parecen al renglón del archivo (código o nombre), el mejor primero.
List<Scored<Product>> matchProducts(String code, String name, Iterable<Product> products, {int top = 6}) {
  final c = compact(code);
  final out = <Scored<Product>>[];
  for (final p in products) {
    var s = 0.0;
    final sku = compact(p.sku);
    if (c.isNotEmpty && sku.isNotEmpty) {
      if (sku == c) {
        s = 1.0;
      } else if (c.length >= 4 && sku.length >= 4 && (sku.contains(c) || c.contains(sku))) {
        s = 0.8;
      }
    }
    final n = name.trim().isEmpty ? 0.0 : nameSim(name, p.name);
    if (n > s) s = n;
    if (s > 0.2) out.add(Scored(p, s));
  }
  out.sort((a, b) => b.score.compareTo(a.score));
  return out.take(top).toList();
}

/// Los clientes que más se parecen por RIF (exacto) o por nombre.
List<Scored<Client>> matchClients(String name, String rif, Iterable<Client> clients, {int top = 5}) {
  final r = compact(rif);
  final out = <Scored<Client>>[];
  for (final c in clients) {
    var s = 0.0;
    final cr = compact(c.rif ?? '');
    if (r.length >= 6 && cr.isNotEmpty) {
      final rd = r.replaceAll(RegExp(r'[a-z]'), ''), cd = cr.replaceAll(RegExp(r'[a-z]'), '');
      if (cr == r || (rd.length >= 6 && rd == cd)) s = 1.0;
    }
    final n = name.trim().isEmpty ? 0.0 : nameSim(name, c.name);
    if (n > s) s = n;
    if (s > 0.2) out.add(Scored(c, s));
  }
  out.sort((a, b) => b.score.compareTo(a.score));
  return out.take(top).toList();
}

/// El vendedor que más se parece al nombre del archivo (o null si ninguno se acerca).
Seller? matchSeller(String name, Iterable<Seller> sellers) {
  if (name.trim().isEmpty) return null;
  Seller? best;
  var bestScore = 0.0;
  final nn = compact(name);
  for (final s in sellers) {
    var sc = nameSim(name, s.name);
    final sn = compact(s.name);
    if (nn.isNotEmpty && sn.isNotEmpty && (sn.contains(nn) || nn.contains(sn))) sc = sc < 0.7 ? 0.7 : sc;
    if (sc > bestScore) {
      bestScore = sc;
      best = s;
    }
  }
  return bestScore >= 0.5 ? best : null;
}
