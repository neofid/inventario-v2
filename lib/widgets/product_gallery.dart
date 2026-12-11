import 'package:flutter/material.dart';
import 'cached_photo.dart';

/// Galería a pantalla completa de las fotos de un producto, para mostrárselas
/// al cliente: se pasa de una a otra deslizando, y se amplía con los dedos.
Future<void> showProductGallery(
  BuildContext context, {
  required String name,
  required List<String> urls,
  String? subtitle,
  int initialIndex = 0,
}) {
  return showDialog<void>(
    context: context,
    barrierColor: Colors.black,
    useSafeArea: false,
    builder: (_) => _ProductGallery(name: name, urls: urls, subtitle: subtitle, initialIndex: initialIndex),
  );
}

class _ProductGallery extends StatefulWidget {
  final String name;
  final List<String> urls;
  final String? subtitle;
  final int initialIndex;
  const _ProductGallery({required this.name, required this.urls, this.subtitle, required this.initialIndex});

  @override
  State<_ProductGallery> createState() => _ProductGalleryState();
}

class _ProductGalleryState extends State<_ProductGallery> {
  late final PageController _page = PageController(initialPage: widget.initialIndex);
  late int _index = widget.initialIndex;

  @override
  void dispose() {
    _page.dispose();
    super.dispose();
  }

  void _go(int i) {
    if (i < 0 || i >= widget.urls.length) return;
    _page.animateToPage(i, duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
  }

  @override
  Widget build(BuildContext context) {
    final many = widget.urls.length > 1;
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Stack(
          children: [
            PageView.builder(
              controller: _page,
              itemCount: widget.urls.length,
              onPageChanged: (i) => setState(() => _index = i),
              itemBuilder: (_, i) => InteractiveViewer(
                minScale: 1,
                maxScale: 5,
                child: Center(
                  child: CachedPhoto(
                    widget.urls[i],
                    placeholder: (_) => const Center(child: CircularProgressIndicator(color: Colors.white)),
                    error: (_) => const Icon(Icons.broken_image_outlined, color: Colors.white54, size: 56),
                  ),
                ),
              ),
            ),
            // Encabezado
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: Container(
                padding: const EdgeInsets.fromLTRB(16, 10, 8, 18),
                decoration: const BoxDecoration(
                  gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Colors.black87, Colors.transparent]),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(widget.name, maxLines: 2, overflow: TextOverflow.ellipsis,
                              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 16)),
                          if (widget.subtitle != null)
                            Text(widget.subtitle!, style: const TextStyle(color: Colors.white70, fontSize: 13)),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: 'Cerrar',
                      icon: const Icon(Icons.close_rounded, color: Colors.white, size: 28),
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                  ],
                ),
              ),
            ),
            // Flechas (útiles en escritorio) e indicador
            if (many && _index > 0)
              Positioned(
                left: 6,
                top: 0,
                bottom: 0,
                child: Center(child: IconButton.filledTonal(onPressed: () => _go(_index - 1), icon: const Icon(Icons.chevron_left_rounded))),
              ),
            if (many && _index < widget.urls.length - 1)
              Positioned(
                right: 6,
                top: 0,
                bottom: 0,
                child: Center(child: IconButton.filledTonal(onPressed: () => _go(_index + 1), icon: const Icon(Icons.chevron_right_rounded))),
              ),
            if (many)
              Positioned(
                bottom: 18,
                left: 0,
                right: 0,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    for (var i = 0; i < widget.urls.length; i++)
                      Container(
                        width: i == _index ? 10 : 7,
                        height: i == _index ? 10 : 7,
                        margin: const EdgeInsets.symmetric(horizontal: 4),
                        decoration: BoxDecoration(shape: BoxShape.circle, color: i == _index ? Colors.white : Colors.white38),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
