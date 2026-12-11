import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';

/// Fotos de productos guardadas en el teléfono: una vez vistas (o descargadas de antemano) se ven sin internet.
class PhotoCache {
  PhotoCache._();
  static final CacheManager manager = CacheManager(Config('fotos_productos', stalePeriod: const Duration(days: 120), maxNrOfCacheObjects: 3000));

  /// Descarga la foto al teléfono si todavía no está (no falla si no hay internet).
  static Future<void> prefetch(String url) async {
    try {
      await manager.getSingleFile(url);
    } catch (_) {}
  }
}

/// Imagen de internet con copia en el teléfono.
class CachedPhoto extends StatelessWidget {
  final String url;
  final BoxFit fit;
  final int? cacheWidth;
  final Widget Function(BuildContext)? placeholder;
  final Widget Function(BuildContext)? error;
  const CachedPhoto(this.url, {super.key, this.fit = BoxFit.contain, this.cacheWidth, this.placeholder, this.error});

  @override
  Widget build(BuildContext context) {
    return CachedNetworkImage(
      imageUrl: url,
      cacheManager: PhotoCache.manager,
      fit: fit,
      fadeInDuration: Duration.zero,
      fadeOutDuration: Duration.zero,
      placeholder: (c, _) => placeholder?.call(c) ?? const Center(child: SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2))),
      errorWidget: (c, _, __) => error?.call(c) ?? const Center(child: Icon(Icons.image_not_supported_outlined, color: Colors.grey)),
    );
  }
}
