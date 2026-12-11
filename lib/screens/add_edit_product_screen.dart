import '../utils/form_errors.dart';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../utils/app_update_stub.dart' if (dart.library.js_interop) '../utils/app_update_web.dart';
import '../utils/safe_pick.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';
import '../models/product.dart';
import '../providers/currency_provider.dart';
import '../providers/inventory_provider.dart';
import '../services/supabase_service.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as path;
import '../utils/notification_helper.dart';
import '../widgets/product_barcode_section.dart';
import '../widgets/stock_baja_dialog.dart';

class AddEditProductScreen extends StatefulWidget {
  final Product? product;

  const AddEditProductScreen({super.key, this.product});

  @override
  State<AddEditProductScreen> createState() => _AddEditProductScreenState();
}

class _AddEditProductScreenState extends State<AddEditProductScreen> {
  final _formKey = GlobalKey<FormState>();
  late String _name;
  final _nameCtrl = TextEditingController();
  final _skuCtrl = TextEditingController();
  late String _sku;
  late double _price;
  late double _cost;
  late double _marginPct;
  final _costCtrl   = TextEditingController();
  final _priceCtrl  = TextEditingController();
  final _marginCtrl = TextEditingController();
  final _costBoxCtrl = TextEditingController(); // costo por caja (= costo por unidad x unidades por caja)
  final _priceUnitCtrl = TextEditingController(); // precio por unidad (= precio por caja / unidades por caja)
  final _unitsPerBoxCtrl = TextEditingController();
  final _weightCtrl = TextEditingController();
  final _barcodeCtrl = TextEditingController();
  final _qtyCtrl = TextEditingController();
  final _minStockCtrl = TextEditingController();
  late int _quantity;
  late int _minStock;
  late int _unitsPerBox;
  late bool _active;
  late String? _category;
  late String? _presentation;
  late String? _marca;
  // Hasta 3 imágenes por producto. Índice 0 = imagen principal (la que se
  // ve en las listas/catálogo), 1 y 2 = fotos adicionales.
  final List<XFile?> _imageFiles = [null, null, null];
  final List<String?> _initialImagePaths = [null, null, null];
  // Copia sin mutar de lo que había al abrir el formulario, para saber qué
  // imagen borrar de Supabase Storage si el usuario la reemplaza o quita.
  final List<String?> _originalImagePaths = [null, null, null];
  final List<bool> _removedSlot = [false, false, false];
  Key _categoryDropdownKey = UniqueKey();
  Key _presentationDropdownKey = UniqueKey();
  Key _marcaDropdownKey = UniqueKey();

  bool get _isEditing => widget.product != null;

  // Acepta coma o punto decimal (teclados en español): con coma, tryParse devolvía null y el valor se perdía.
  static double? _num(String? v) => double.tryParse((v ?? '').trim().replaceAll(',', '.'));

  @override
  void initState() {
    super.initState();
    _name = widget.product?.name ?? '';
    _nameCtrl.text = _name;
    _sku = widget.product?.sku ?? '';
    _skuCtrl.text = _sku;
    _cost  = widget.product?.averageCost ?? 0.0;
    _price = widget.product?.price ?? 0.0;
    // El costo es por unidad y el precio por caja (si el producto tiene caja):
    // la ganancia se calcula contra el costo de la caja completa.
    final boxForMargin = (widget.product?.unitsPerBox ?? 1) > 1 ? widget.product!.unitsPerBox : 1;
    final costBoxForMargin = _cost * boxForMargin;
    _marginPct = (costBoxForMargin > 0 && _price > costBoxForMargin)
        ? ((_price - costBoxForMargin) / costBoxForMargin * 100)
        : 0.0;
    _costCtrl.text  = _cost  > 0 ? _cost.toStringAsFixed(4)  : '';
    _priceCtrl.text = _price > 0 ? _price.toStringAsFixed(4) : '';
    _marginCtrl.text = _marginPct > 0 ? _marginPct.toStringAsFixed(2) : '';
    // Pre-fill global margin when creating a new product with no price
    if (!_isEditing && _marginPct == 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final cp = context.read<CurrencyProvider>();
        if (cp.globalMarginPct > 0 && _marginCtrl.text.isEmpty) {
          setState(() {
            _marginPct = cp.globalMarginPct;
            _marginCtrl.text = cp.globalMarginPct.toStringAsFixed(2);
          });
        }
      });
    }
    _quantity = widget.product?.quantity ?? 0;
    _barcodeCtrl.text = widget.product?.barcode ?? '';
    _minStock = widget.product?.minStock ?? 0;
    _unitsPerBox = widget.product?.unitsPerBox ?? 1;
    _unitsPerBoxCtrl.text = _unitsPerBox > 1 ? _unitsPerBox.toString() : '';
    _qtyCtrl.text = _quantity.toString();
    _minStockCtrl.text = _minStock > 0 ? _minStock.toString() : '';
    _syncBoxUnit(); // después de cargar las unidades por caja (usa ese valor)
    final w = widget.product?.weightKg;
    _weightCtrl.text = (w == null || w <= 0) ? '' : w.toString().replaceAll('.', ',');
    _active = widget.product?.active ?? true;
    _category = widget.product?.category ?? '';
    _presentation = widget.product?.presentation ?? '';
    _initialImagePaths[0] = widget.product?.imagePath;
    _initialImagePaths[1] = widget.product?.imagePath2;
    _initialImagePaths[2] = widget.product?.imagePath3;
    _originalImagePaths[0] = widget.product?.imagePath;
    _originalImagePaths[1] = widget.product?.imagePath2;
    _originalImagePaths[2] = widget.product?.imagePath3;
    _marca = widget.product?.marca ?? '';
    if (_category!.isEmpty) _category = null;
    if (_presentation!.isEmpty) _presentation = null;
    if (_marca!.isEmpty) _marca = null;
  }

  @override
  void dispose() {
    _qtyCtrl.dispose();
    _minStockCtrl.dispose();
    _nameCtrl.dispose();
    _skuCtrl.dispose();
    _costCtrl.dispose();
    _priceCtrl.dispose();
    _marginCtrl.dispose();
    _costBoxCtrl.dispose();
    _priceUnitCtrl.dispose();
    _unitsPerBoxCtrl.dispose();
    _weightCtrl.dispose();
    _barcodeCtrl.dispose();
    super.dispose();
  }

  // Cuando el producto se vende por caja (unitsPerBox > 1), "Costo por
  // unidad" sigue siendo por unidad, pero el % de ganancia y el Precio de
  // Venta se calculan sobre el costo de la CAJA completa, porque
  // `_price`/product.price es justamente el precio que se usa como precio
  // de caja al facturar (ver selector Unidad/Caja en Ventas y Compras).
  double get _costPerBox =>
      (_num(_costCtrl.text) ?? 0.0) * (_unitsPerBox > 1 ? _unitsPerBox : 1);

  int get _box => _unitsPerBox > 1 ? _unitsPerBox : 1;

  /// Mantiene a la par los campos por caja y por unidad (costo y precio).
  void _syncBoxUnit({bool skipCostBox = false, bool skipPriceUnit = false}) {
    final cost = double.tryParse(_costCtrl.text.replaceAll(',', '.')) ?? 0.0;
    final price = double.tryParse(_priceCtrl.text.replaceAll(',', '.')) ?? 0.0;
    if (!skipCostBox) _costBoxCtrl.text = cost > 0 ? (cost * _box).toStringAsFixed(4) : '';
    if (!skipPriceUnit) _priceUnitCtrl.text = price > 0 ? (price / _box).toStringAsFixed(4) : '';
  }

  void _recalcPrice({bool keepCostBox = false}) {
    final costBox = _costPerBox;
    final margin = _num(_marginCtrl.text) ?? 0.0;
    if (costBox > 0 && margin >= 0) {
      final price = costBox * (1 + margin / 100);
      _priceCtrl.text = price.toStringAsFixed(4);
      _price = price;
    }
    _syncBoxUnit(skipCostBox: keepCostBox);
  }

  void _recalcMargin() {
    final costBox = _costPerBox;
    final price = _num(_priceCtrl.text) ?? 0.0;
    if (costBox > 0 && price >= costBox) {
      final margin = (price - costBox) / costBox * 100;
      _marginCtrl.text = margin.toStringAsFixed(2);
      _marginPct = margin;
    }
  }

  Widget _priceBoxField() => TextFormField(
        controller: _priceCtrl,
        decoration: InputDecoration(
          labelText: _unitsPerBox > 1 ? 'Precio por caja' : 'Precio de Venta',
          prefixIcon: const Icon(Icons.payments_outlined),
          prefixText: '\$ ',
        ),
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        textInputAction: TextInputAction.next,
        validator: (value) {
          if (value != null && value.isNotEmpty && _num(value) == null) return 'Número inválido';
          return null;
        },
        onChanged: (_) => setState(() {
          _price = _num(_priceCtrl.text) ?? 0.0;
          _recalcMargin();
          _syncBoxUnit(skipCostBox: true);
        }),
        onSaved: (value) => _price = _num(value!) ?? 0.0,
      );

  Widget _costUnitField() => TextFormField(
        controller: _costCtrl,
        decoration: const InputDecoration(
          labelText: 'Costo por unidad',
          prefixIcon: Icon(Icons.price_change_outlined),
          prefixText: '\$ ',
        ),
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        textInputAction: TextInputAction.next,
        onChanged: (_) => setState(() {
          _cost = _num(_costCtrl.text) ?? 0.0;
          _recalcPrice();
        }),
      );

  Future<void> _pickImage(int slot) async {
    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.outlineVariant,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(height: 16),
              const Text('Seleccionar imagen',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
              const SizedBox(height: 16),
              ListTile(
                leading: const Icon(Icons.camera_alt_rounded),
                title: const Text('Tomar foto'),
                onTap: () => Navigator.pop(ctx, ImageSource.camera),
              ),
              ListTile(
                leading: const Icon(Icons.photo_library_rounded),
                title: const Text('Elegir de galería'),
                onTap: () => Navigator.pop(ctx, ImageSource.gallery),
              ),
            ],
          ),
        ),
      ),
    );

    if (source == null) return;

    final pickedFile = await pickImageSafe(source: source, imageQuality: 50, maxWidth: 800);

    if (pickedFile != null) {
      setState(() {
        _imageFiles[slot] = pickedFile;
        _removedSlot[slot] = false;
      });
    }
  }

  void _removeImage(int slot) {
    setState(() {
      _imageFiles[slot] = null;
      if (_initialImagePaths[slot] != null) _removedSlot[slot] = true;
      _initialImagePaths[slot] = null;
    });
  }

  Future<void> _saveForm() async {
    if (!_formKey.currentState!.validate()) {
      final err = scrollToFirstFormError(_formKey.currentContext);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('No se guardó: ${err ?? 'revisa los campos marcados en rojo'}')));
      return;
    }
    _formKey.currentState!.save();
    // nombre y SKU se toman directo de sus campos (con onSaved solo, a veces se enviaba el valor anterior)
    _name = _nameCtrl.text.trim();
    _sku = _skuCtrl.text.trim();
    if (!_isEditing) _quantity = int.tryParse(_qtyCtrl.text.trim()) ?? 0;
    _minStock = int.tryParse(_minStockCtrl.text.trim()) ?? 0;
    debugPrint('Guardar producto: nombre="$_name" (campo="${_nameCtrl.text}")');
    // constancia de lo que se envía (para revisar si un nombre editado no queda guardado)
    if (_isEditing) {
      SupabaseService.logClientError('producto_guardar',
          'id=${widget.product?.id} antes="${widget.product?.name}" campo="${_nameCtrl.text}" enviado="$_name" build=${runningBuild()}');
    }

    final provider = Provider.of<InventoryProvider>(context, listen: false);
    if (!mounted) return;

    // Mostrar loading
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => const AlertDialog(
        content: Row(
          children: [
            CircularProgressIndicator(),
            SizedBox(width: 16),
            Text('Guardando producto...'),
          ],
        ),
      ),
    );

    try {
      // Hasta 3 imágenes: para cada slot, sube la nueva si se eligió una,
      // borra la anterior de Storage si se reemplazó o se quitó, y conserva
      // la que ya había si no se tocó ese slot.
      final finalImagePaths = List<String?>.from(_initialImagePaths);
      for (var slot = 0; slot < 3; slot++) {
        final newFile = _imageFiles[slot];
        final original = _originalImagePaths[slot];

        if (newFile != null) {
          try {
            String? uploaded = original;
            if (!kIsWeb) {
              final appDir = await getApplicationDocumentsDirectory();
              final fileName = path.basename(newFile.path);
              final savedImageFile = File('${appDir.path}/$fileName');
              await File(newFile.path).copy(savedImageFile.path);
              uploaded = savedImageFile.path;
            }

            final imageUrl = await SupabaseService.uploadProductImage(newFile, _sku);
            if (imageUrl != null) {
              uploaded = imageUrl;
              debugPrint('✅ Imagen ${slot + 1} subida exitosamente: $imageUrl');
              if (original != null && original.isNotEmpty && original.startsWith('http')) {
                await SupabaseService.deleteProductImage(original);
              }
            } else {
              debugPrint('⚠️ No se pudo subir la imagen ${slot + 1} a Supabase, usando ruta local');
            }

            if (!kIsWeb && original != null && original.isNotEmpty && !original.startsWith('http')) {
              final oldImage = File(original);
              if (await oldImage.exists()) await oldImage.delete();
            }

            finalImagePaths[slot] = uploaded;
          } catch (e) {
            debugPrint('❌ Error al guardar la imagen ${slot + 1}: $e');
          }
        } else if (_removedSlot[slot] && original != null && original.isNotEmpty) {
          // El usuario quitó esta foto sin reemplazarla.
          if (original.startsWith('http')) {
            await SupabaseService.deleteProductImage(original);
          } else if (!kIsWeb) {
            final oldImage = File(original);
            if (await oldImage.exists()) await oldImage.delete();
          }
          finalImagePaths[slot] = null;
        }
      }

      _cost  = _num(_costCtrl.text)  ?? _cost;
      _price = _num(_priceCtrl.text) ?? _price;
      final newProduct = Product(
        id: widget.product?.id,
        name: _name,
        sku: _sku,
        price: _price,
        quantity: _quantity,
        minStock: _minStock,
        category: _category ?? '',
        presentation: _presentation ?? '',
        marca: _marca ?? '',
        imagePath: finalImagePaths[0],
        imagePath2: finalImagePaths[1],
        imagePath3: finalImagePaths[2],
        averageCost: _cost,
        unitsPerBox: _unitsPerBox,
        active: _active,
        barcode: _barcodeCtrl.text.trim().isEmpty ? null : _barcodeCtrl.text.trim(),
        weightKg: double.tryParse(_weightCtrl.text.trim().replaceAll(',', '.')),
      );

      bool success;
      if (!_isEditing) {
        success = await provider.addProduct(newProduct);
      } else {
        success = await provider.updateProduct(newProduct);
      }

      if (!mounted) return;
      Navigator.of(context).pop(); // Cerrar loading

      if (success) {
        Navigator.of(context).pop(); // Cerrar pantalla
        if (!mounted) return;
        NotificationHelper.showSuccess(
          context,
          message: _isEditing ? 'Producto actualizado correctamente' : 'Producto agregado correctamente',
        );
      } else {
        if (!mounted) return;
        NotificationHelper.showError(
          context,
          message: provider.errorMessage ?? 'Error al guardar el producto',
        );
      }
    } catch (e) {
      debugPrint('❌ Error inesperado al guardar: $e');
      if (!mounted) return;
      Navigator.of(context).pop(); // Cerrar loading
      NotificationHelper.showError(
        context,
        message: 'Error inesperado: $e',
      );
    }
  }

  void _showAddPresentationDialog() {
    final textController = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) {
        return AlertDialog(
          title: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.secondaryContainer,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(Icons.inventory_2_outlined,
                    color: Theme.of(context).colorScheme.secondary, size: 20),
              ),
              const SizedBox(width: 12),
              const Text('Nueva Presentación'),
            ],
          ),
          content: TextField(
            controller: textController,
            decoration: const InputDecoration(
              hintText: 'Ej: CAJA 12 UNIDADES, BOLSA 500GR...',
            ),
            autofocus: true,
            textCapitalization: TextCapitalization.characters,
            inputFormatters: [
              TextInputFormatter.withFunction(
                (oldValue, newValue) =>
                    newValue.copyWith(text: newValue.text.toUpperCase()),
              ),
            ],
          ),
          actions: [
            TextButton(
              child: const Text('Cancelar'),
              onPressed: () => Navigator.of(ctx).pop(),
            ),
            ElevatedButton(
              child: const Text('Añadir'),
              onPressed: () async {
                final newPresentation = textController.text.trim();
                if (newPresentation.isNotEmpty) {
                  final provider =
                      Provider.of<InventoryProvider>(context, listen: false);
                  Navigator.of(ctx).pop();

                  final existing = provider.presentations.firstWhere(
                    (p) => p.toLowerCase() == newPresentation.toLowerCase(),
                    orElse: () => '',
                  );

                  final toSet =
                      existing.isEmpty ? newPresentation : existing;
                  if (existing.isEmpty) {
                    await provider.addPresentation(newPresentation);
                  }

                  setState(() {
                    _presentation = toSet;
                    _presentationDropdownKey = UniqueKey();
                  });
                }
              },
            ),
          ],
        );
      },
    );
  }

  void _showAddMarcaDialog() {
    final textController = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) {
        return AlertDialog(
          title: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.tertiaryContainer,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(Icons.branding_watermark_outlined,
                    color: Theme.of(context).colorScheme.tertiary, size: 20),
              ),
              const SizedBox(width: 12),
              const Text('Nueva Marca'),
            ],
          ),
          content: TextField(
            controller: textController,
            decoration: const InputDecoration(
              hintText: 'Ej: SAMSUNG, NIKE, UNILEVER...',
            ),
            autofocus: true,
            textCapitalization: TextCapitalization.characters,
            inputFormatters: [
              TextInputFormatter.withFunction(
                (oldValue, newValue) =>
                    newValue.copyWith(text: newValue.text.toUpperCase()),
              ),
            ],
          ),
          actions: [
            TextButton(
              child: const Text('Cancelar'),
              onPressed: () => Navigator.of(ctx).pop(),
            ),
            ElevatedButton(
              child: const Text('Añadir'),
              onPressed: () async {
                final newMarca = textController.text.trim();
                if (newMarca.isNotEmpty) {
                  final provider =
                      Provider.of<InventoryProvider>(context, listen: false);
                  Navigator.of(ctx).pop();
                  final existing = provider.marcas.firstWhere(
                    (m) => m.toLowerCase() == newMarca.toLowerCase(),
                    orElse: () => '',
                  );
                  final toSet = existing.isEmpty ? newMarca : existing;
                  if (existing.isEmpty) await provider.addMarca(newMarca);
                  setState(() {
                    _marca = toSet;
                    _marcaDropdownKey = UniqueKey();
                  });
                }
              },
            ),
          ],
        );
      },
    );
  }

  void _showAddCategoryDialog() {
    final textController = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) {
        return AlertDialog(
          title: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.primaryContainer,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(Icons.category_rounded,
                    color: Theme.of(context).colorScheme.primary, size: 20),
              ),
              const SizedBox(width: 12),
              const Text('Nueva Categoría'),
            ],
          ),
          content: TextField(
            controller: textController,
            decoration: const InputDecoration(
              hintText: "Nombre de la categoría",
            ),
            autofocus: true,
            textCapitalization: TextCapitalization.characters,
            inputFormatters: [
              TextInputFormatter.withFunction(
                (oldValue, newValue) =>
                    newValue.copyWith(text: newValue.text.toUpperCase()),
              ),
            ],
          ),
          actions: [
            TextButton(
              child: const Text('Cancelar'),
              onPressed: () => Navigator.of(ctx).pop(),
            ),
            ElevatedButton(
              child: const Text('Añadir'),
              onPressed: () async {
                final newCategory = textController.text.trim();
                if (newCategory.isNotEmpty) {
                  final provider =
                      Provider.of<InventoryProvider>(context, listen: false);
                  Navigator.of(ctx).pop();

                  final existingCategory = provider.categories.firstWhere(
                    (c) => c.toLowerCase() == newCategory.toLowerCase(),
                    orElse: () => '',
                  );

                  String categoryToSet;
                  if (existingCategory.isEmpty) {
                    await provider.addCategory(newCategory);
                    categoryToSet = newCategory;
                  } else {
                    categoryToSet = existingCategory;
                  }

                  setState(() {
                    _category = categoryToSet;
                    _categoryDropdownKey = UniqueKey();
                  });
                }
              },
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: Text(_isEditing ? 'Editar Producto' : 'Nuevo Producto'),
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 800),
          child: Form(
            key: _formKey,
            child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            // Imagen del producto
            _buildImageSection(colorScheme),
            const SizedBox(height: 24),

            // Sección: Información básica
            _buildSectionHeader('Información Básica', Icons.info_outline_rounded),
            const SizedBox(height: 12),
            TextFormField(
              controller: _nameCtrl,
              decoration: const InputDecoration(
                labelText: 'Nombre del Producto',
                prefixIcon: Icon(Icons.label_outline_rounded),
              ),
              textInputAction: TextInputAction.next,
              textCapitalization: TextCapitalization.characters,
              inputFormatters: [
                TextInputFormatter.withFunction(
                  (oldValue, newValue) =>
                      newValue.copyWith(text: newValue.text.toUpperCase()),
                ),
              ],
              validator: (value) => (value == null || value.isEmpty)
                  ? 'Ingrese un nombre'
                  : null,
              onSaved: (value) => _name = _nameCtrl.text,
            ),
            const SizedBox(height: 14),
            TextFormField(
              controller: _skuCtrl,
              decoration: const InputDecoration(
                labelText: 'SKU',
                prefixIcon: Icon(Icons.qr_code_rounded),
              ),
              textInputAction: TextInputAction.next,
              textCapitalization: TextCapitalization.characters,
              inputFormatters: [
                TextInputFormatter.withFunction(
                  (oldValue, newValue) =>
                      newValue.copyWith(text: newValue.text.toUpperCase()),
                ),
              ],
              validator: (value) => (value == null || value.isEmpty)
                  ? 'Ingrese un SKU'
                  : null,
              onSaved: (value) => _sku = value!,
            ),
            const SizedBox(height: 14),
            // Categoría
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Consumer<InventoryProvider>(
                    builder: (context, provider, child) {
                      final items = Set<String>.from(provider.categories);
                      if (_category != null && !items.contains(_category)) {
                        items.add(_category!);
                      }
                      return DropdownButtonFormField<String>(
                        key: _categoryDropdownKey,
                        // ignore: deprecated_member_use
                        initialValue: _category,
                        hint: const Text('Seleccione categoría'),
                        decoration: const InputDecoration(
                          labelText: 'Categoría',
                          prefixIcon: Icon(Icons.category_outlined),
                        ),
                        items: items
                            .map((category) => DropdownMenuItem(
                                  value: category,
                                  child: Text(category),
                                ))
                            .toList(),
                        onChanged: (value) => _category = value,
                        onSaved: (value) => _category = value,
                        validator: (value) => (value == null || value.isEmpty)
                            ? 'Seleccione una categoría'
                            : null,
                      );
                    },
                  ),
                ),
                const SizedBox(width: 8),
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: IconButton.filled(
                    onPressed: _showAddCategoryDialog,
                    icon: const Icon(Icons.add_rounded),
                    tooltip: 'Nueva categoría',
                    style: IconButton.styleFrom(
                      backgroundColor: colorScheme.primaryContainer,
                      foregroundColor: colorScheme.primary,
                    ),
                  ),
                ),
              ],
            ),

            const SizedBox(height: 14),
            // Presentación
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Consumer<InventoryProvider>(
                    builder: (context, provider, child) {
                      final items =
                          Set<String>.from(provider.presentations);
                      if (_presentation != null &&
                          !items.contains(_presentation)) {
                        items.add(_presentation!);
                      }
                      return DropdownButtonFormField<String>(
                        key: _presentationDropdownKey,
                        // ignore: deprecated_member_use
                        initialValue: _presentation,
                        hint: const Text('Seleccione presentación'),
                        decoration: const InputDecoration(
                          labelText: 'Presentación',
                          prefixIcon: Icon(Icons.inventory_2_outlined),
                        ),
                        items: items
                            .map((p) => DropdownMenuItem(
                                  value: p,
                                  child: Text(p),
                                ))
                            .toList(),
                        onChanged: (value) => _presentation = value,
                        onSaved: (value) => _presentation = value,
                      );
                    },
                  ),
                ),
                const SizedBox(width: 8),
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: IconButton.filled(
                    onPressed: _showAddPresentationDialog,
                    icon: const Icon(Icons.add_rounded),
                    tooltip: 'Nueva presentación',
                    style: IconButton.styleFrom(
                      backgroundColor: colorScheme.secondaryContainer,
                      foregroundColor: colorScheme.secondary,
                    ),
                  ),
                ),
              ],
            ),

            const SizedBox(height: 14),
            // Marca
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Consumer<InventoryProvider>(
                    builder: (context, provider, child) {
                      final items = Set<String>.from(provider.marcas);
                      if (_marca != null && !items.contains(_marca)) {
                        items.add(_marca!);
                      }
                      return DropdownButtonFormField<String>(
                        key: _marcaDropdownKey,
                        // ignore: deprecated_member_use
                        initialValue: _marca,
                        hint: const Text('Seleccione marca'),
                        decoration: const InputDecoration(
                          labelText: 'Marca',
                          prefixIcon: Icon(Icons.branding_watermark_outlined),
                        ),
                        items: items
                            .map((m) => DropdownMenuItem(
                                  value: m,
                                  child: Text(m),
                                ))
                            .toList(),
                        onChanged: (value) => _marca = value,
                        onSaved: (value) => _marca = value,
                      );
                    },
                  ),
                ),
                const SizedBox(width: 8),
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: IconButton.filled(
                    onPressed: _showAddMarcaDialog,
                    icon: const Icon(Icons.add_rounded),
                    tooltip: 'Nueva marca',
                    style: IconButton.styleFrom(
                      backgroundColor: colorScheme.tertiaryContainer,
                      foregroundColor: colorScheme.tertiary,
                    ),
                  ),
                ),
              ],
            ),

            const SizedBox(height: 28),

            _buildSectionHeader('Código de barras y QR', Icons.qr_code_2_rounded),
            const SizedBox(height: 12),
            ProductBarcodeSection(controller: _barcodeCtrl, productId: widget.product?.id),

            const SizedBox(height: 28),

            // Sección: Precio y Stock
            _buildSectionHeader('Precio y Existencia', Icons.attach_money_rounded),
            const SizedBox(height: 12),

            // Costo: por caja y por unidad (si el producto viene en cajas), enlazados entre sí
            if (_unitsPerBox > 1)
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(
                  child: TextFormField(
                    controller: _costBoxCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Costo por caja',
                      prefixIcon: Icon(Icons.price_change_outlined),
                      prefixText: '\$ ',
                    ),
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    textInputAction: TextInputAction.next,
                    onChanged: (v) => setState(() {
                      final b = double.tryParse(v.replaceAll(',', '.')) ?? 0.0;
                      _cost = b / _box;
                      _costCtrl.text = _cost > 0 ? _cost.toStringAsFixed(4) : '';
                      _recalcPrice(keepCostBox: true);
                    }),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(child: _costUnitField()),
              ])
            else
              _costUnitField(),
            const SizedBox(height: 14),

            // Precio de venta: por caja y por unidad (si el producto viene en cajas), enlazados entre sí
            if (_unitsPerBox > 1)
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(child: _priceBoxField()),
                const SizedBox(width: 12),
                Expanded(
                  child: TextFormField(
                    controller: _priceUnitCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Precio por unidad',
                      prefixIcon: Icon(Icons.payments_outlined),
                      prefixText: '\$ ',
                    ),
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    textInputAction: TextInputAction.next,
                    onChanged: (v) => setState(() {
                      final u = double.tryParse(v.replaceAll(',', '.')) ?? 0.0;
                      _price = u * _box;
                      _priceCtrl.text = _price > 0 ? _price.toStringAsFixed(4) : '';
                      _recalcMargin();
                    }),
                  ),
                ),
              ])
            else
              _priceBoxField(),
            const SizedBox(height: 14),
            // % Ganancia
            TextFormField(
              controller: _marginCtrl,
              decoration: InputDecoration(
                labelText: '% Ganancia',
                prefixIcon: const Icon(Icons.trending_up_rounded),
                suffixText: '%',
                helperText: _unitsPerBox > 1
                    ? 'Calcula el precio de la caja automáticamente'
                    : 'Calcula el precio automáticamente',
              ),
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              textInputAction: TextInputAction.next,
              onChanged: (_) => setState(() { _marginPct = _num(_marginCtrl.text) ?? 0.0; _recalcPrice(); }),
            ),
            const SizedBox(height: 14),

            Row(
              children: [
                Expanded(
                  child: TextFormField(
                    controller: _qtyCtrl,
                    readOnly: _isEditing,
                    decoration: InputDecoration(
                      labelText: _isEditing ? 'Existencia actual (solo lectura)' : 'Existencia inicial',
                      prefixIcon: Icon(_isEditing ? Icons.lock_outline_rounded : Icons.inventory_outlined),
                      filled: _isEditing,
                    ),
                    keyboardType: TextInputType.number,
                    textInputAction: TextInputAction.next,
                    validator: (value) {
                      if (value == null || value.isEmpty) return null;
                      if (int.tryParse(value) == null) return 'Inválido';
                      return null;
                    },
                    onSaved: (value) {
                      if (!_isEditing) _quantity = int.tryParse(value ?? '') ?? 0;
                    },
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: TextFormField(
                    controller: _minStockCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Existencia Mínima',
                      prefixIcon: Icon(Icons.warning_amber_rounded),
                    ),
                    keyboardType: TextInputType.number,
                    textInputAction: TextInputAction.done,
                    validator: (value) {
                      if (value == null || value.isEmpty) return null;
                      if (int.tryParse(value) == null) return 'Inválido';
                      return null;
                    },
                    onSaved: (value) =>
                        _minStock = int.tryParse(value ?? '') ?? 0,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            // unidades por caja y peso de la caja, en una sola línea (en pantallas angostas, uno debajo del otro)
            LayoutBuilder(
              builder: (context, box) {
                final unitsField = TextFormField(
              controller: _unitsPerBoxCtrl,
              decoration: const InputDecoration(
                labelText: 'Unidades por caja',
                hintText: 'Opcional. Ej: 12',
                helperText:
                    'Si lo llenas, al facturar podrás elegir Unidad o Caja. El precio y el % de ganancia de arriba pasan a calcularse sobre el precio de la caja completa (costo por unidad × unidades por caja).',
                helperMaxLines: 4,
                prefixIcon: Icon(Icons.inventory_2_outlined),
              ),
              keyboardType: TextInputType.number,
              textInputAction: TextInputAction.done,
              validator: (value) {
                if (value == null || value.trim().isEmpty) return null;
                final n = int.tryParse(value.trim());
                if (n == null || n < 1) return 'Inválido';
                return null;
              },
              onChanged: (v) => setState(() {
                _unitsPerBox = int.tryParse(v.trim()) ?? 1;
                _recalcPrice();
                _syncBoxUnit();
              }),
              onSaved: (value) =>
                  _unitsPerBox = int.tryParse((value ?? '').trim()) ?? 1,
            );
                final weightField = TextFormField(
              controller: _weightCtrl,
              decoration: InputDecoration(
                labelText: _unitsPerBox > 1 ? 'Peso de la caja (kg)' : 'Peso por unidad (kg)',
                hintText: 'Opcional. Ej: 4,8',
                helperText: () {
                  final w = double.tryParse(_weightCtrl.text.trim().replaceAll(',', '.'));
                  final base = 'Se usa para no pasar la capacidad del camión al armar una ruta.';
                  if (_unitsPerBox > 1 && w != null && w > 0) {
                    return '$base Cada unidad suelta pesa ≈ ${(w / _unitsPerBox).toStringAsFixed(3).replaceAll('.', ',')} kg (se calcula sola).';
                  }
                  return _unitsPerBox > 1 ? '$base Escribe lo que pesa la caja completa; el peso por unidad se calcula solo.' : base;
                }(),
                helperMaxLines: 3,
                prefixIcon: const Icon(Icons.scale_outlined),
                suffixText: 'kg',
              ),
              onChanged: (_) => setState(() {}),
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              validator: (value) {
                if (value == null || value.trim().isEmpty) return null;
                final n = double.tryParse(value.trim().replaceAll(',', '.'));
                if (n == null || n < 0) return 'Inválido';
                return null;
              },
            );
                return box.maxWidth >= 520
                    ? Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(child: unitsField),
                          const SizedBox(width: 12),
                          Expanded(child: weightField),
                        ],
                      )
                    : Column(children: [unitsField, const SizedBox(height: 14), weightField]);
              },
            ),

            if (_isEditing) ...[
              const SizedBox(height: 20),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surfaceContainerHighest.withAlpha(90),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: _active,
                  onChanged: (v) => setState(() => _active = v),
                  title: const Text('Producto activo'),
                  subtitle: Text(_active
                      ? 'Se puede seguir vendiendo y comprando normalmente.'
                      : 'Ya no aparecerá para vender ni comprar. Se conserva su historial y reportes.'),
                ),
              ),
            ],

            const SizedBox(height: 32),

            // Botón guardar
            SizedBox(
              height: 52,
              child: ElevatedButton.icon(
                onPressed: _saveForm,
                icon: Icon(_isEditing ? Icons.check_rounded : Icons.add_rounded),
                label: Text(_isEditing ? 'Actualizar Producto' : 'Guardar Producto'),
              ),
            ),
            const SizedBox(height: 16),
          ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildImageSection(ColorScheme colorScheme) {
    return Column(
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            for (var slot = 0; slot < 3; slot++) ...[
              if (slot > 0) const SizedBox(width: 12),
              _buildImageSlot(colorScheme, slot),
            ],
          ],
        ),
        const SizedBox(height: 8),
        Text(
          'Hasta 3 fotos. La primera es la principal (se ve en las listas y el catálogo).',
          style: TextStyle(color: colorScheme.onSurfaceVariant, fontSize: 11.5),
          textAlign: TextAlign.center,
        ),
      ],
    );
  }

  /// La foto de ese lugar en grande, con zoom, y la opción de cambiarla.
  Future<void> _showImageLarge(int slot) async {
    final Widget img;
    final file = _imageFiles[slot];
    final p = _initialImagePaths[slot];
    if (file != null) {
      img = kIsWeb ? Image.network(file.path, fit: BoxFit.contain) : Image.file(File(file.path), fit: BoxFit.contain);
    } else if (p != null && p.startsWith('http')) {
      img = Image.network(p, fit: BoxFit.contain, errorBuilder: (_, __, ___) => const Icon(Icons.broken_image_outlined, size: 60));
    } else if (p != null && p.isNotEmpty && !kIsWeb) {
      img = Image.file(File(p), fit: BoxFit.contain);
    } else {
      return;
    }
    final change = await showDialog<bool>(
      context: context,
      builder: (ctx) => Dialog(
        insetPadding: const EdgeInsets.all(16),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 900, maxHeight: 760),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 0),
              child: Row(children: [
                Expanded(child: Text(slot == 0 ? 'Foto principal' : 'Foto ${slot + 1}', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16))),
                IconButton(onPressed: () => Navigator.pop(ctx, false), icon: const Icon(Icons.close_rounded)),
              ]),
            ),
            Flexible(
              child: Container(
                color: Colors.white,
                width: double.infinity,
                child: InteractiveViewer(minScale: 1, maxScale: 5, child: Center(child: img)),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(12),
              child: Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                OutlinedButton.icon(onPressed: () => Navigator.pop(ctx, true), icon: const Icon(Icons.swap_horiz_rounded, size: 18), label: const Text('Cambiar foto')),
                const SizedBox(width: 8),
                FilledButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cerrar')),
              ]),
            ),
          ]),
        ),
      ),
    );
    if (change == true && mounted) await _pickImage(slot);
  }

  Widget _buildImageSlot(ColorScheme colorScheme, int slot) {
    final hasImage = _imageFiles[slot] != null ||
        (_initialImagePaths[slot] != null && _initialImagePaths[slot]!.isNotEmpty);

    Widget imageContent;
    if (_imageFiles[slot] != null) {
      imageContent = kIsWeb
          ? Container(color: Colors.white, child: Image.network(_imageFiles[slot]!.path, fit: BoxFit.contain))
          : Container(color: Colors.white, child: Image.file(File(_imageFiles[slot]!.path), fit: BoxFit.contain));
    } else if (_initialImagePaths[slot] != null && _initialImagePaths[slot]!.isNotEmpty) {
      final p = _initialImagePaths[slot]!;
      if (p.startsWith('http')) {
        imageContent = Container(
            color: Colors.white,
            child: Image.network(p, fit: BoxFit.contain,
                errorBuilder: (_, __, ___) => Icon(Icons.broken_image_outlined,
                    color: colorScheme.onSurfaceVariant, size: 30)));
      } else if (kIsWeb) {
        imageContent = Icon(Icons.no_photography_outlined,
            color: colorScheme.onSurfaceVariant, size: 30);
      } else {
        imageContent = Container(color: Colors.white, child: Image.file(File(p), fit: BoxFit.contain));
      }
    } else {
      imageContent = Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(slot == 0 ? Icons.add_a_photo_outlined : Icons.add_photo_alternate_outlined,
              size: 26, color: colorScheme.onSurfaceVariant),
          const SizedBox(height: 4),
          Text(
            slot == 0 ? 'Principal' : 'Foto ${slot + 1}',
            style: TextStyle(color: colorScheme.onSurfaceVariant, fontSize: 10.5),
          ),
        ],
      );
    }

    return Stack(
      clipBehavior: Clip.none,
      children: [
        GestureDetector(
          // con foto: se ve en grande (para comprobar que subió la correcta); sin foto: se elige una
          onTap: () => hasImage ? _showImageLarge(slot) : _pickImage(slot),
          child: Container(
            width: 100,
            height: 100,
            decoration: BoxDecoration(
              color: colorScheme.surfaceContainerHighest.withAlpha(80),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: colorScheme.outlineVariant.withAlpha(120),
                width: 2,
                strokeAlign: BorderSide.strokeAlignOutside,
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: imageContent,
          ),
        ),
        if (hasImage)
          Positioned(
            top: -6,
            right: -6,
            child: GestureDetector(
              onTap: () => _removeImage(slot),
              child: Container(
                padding: const EdgeInsets.all(3),
                decoration: BoxDecoration(
                  color: colorScheme.error,
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.white, width: 1.5),
                ),
                child: const Icon(Icons.close_rounded, size: 14, color: Colors.white),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildSectionHeader(String title, IconData icon) {
    return Row(
      children: [
        Icon(icon,
            size: 20, color: Theme.of(context).colorScheme.primary),
        const SizedBox(width: 8),
        Text(
          title,
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w700,
            color: Theme.of(context).colorScheme.primary,
            letterSpacing: 0.3,
          ),
        ),
      ],
    );
  }
}
