import '../utils/rif_search.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class PickablePerson {
  final int id;
  final String name;
  final String? rif;
  const PickablePerson({required this.id, required this.name, this.rif});
}

class PersonPickerScreen extends StatefulWidget {
  final String title;
  final List<PickablePerson> people;
  final int? selectedId;
  final ValueChanged<PickablePerson> onSelected;

  const PersonPickerScreen({
    super.key,
    required this.title,
    required this.people,
    required this.selectedId,
    required this.onSelected,
  });

  @override
  State<PersonPickerScreen> createState() => _PersonPickerScreenState();
}

class _PersonPickerScreenState extends State<PersonPickerScreen> {
  final _searchCtrl = TextEditingController();
  late int? _selectedId = widget.selectedId;
  int _hi = 0; // fila resaltada con las flechas
  final Map<int, GlobalKey> _rowKeys = {};

  void _pick(PickablePerson person) {
    setState(() => _selectedId = person.id);
    widget.onSelected(person);
    Navigator.pop(context);
  }

  void _move(List<PickablePerson> list, int d) {
    if (list.isEmpty) return;
    setState(() => _hi = (_hi.clamp(0, list.length - 1) + d).clamp(0, list.length - 1));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = _rowKeys[list[_hi.clamp(0, list.length - 1)].id]?.currentContext;
      if (ctx != null) Scrollable.ensureVisible(ctx, duration: const Duration(milliseconds: 80), alignment: 0.5);
    });
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  String _initials(String name) => name
      .trim()
      .split(' ')
      .take(2)
      .map((w) => w.isNotEmpty ? w[0] : '')
      .join()
      .toUpperCase();

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final query = _searchCtrl.text.trim().toLowerCase();
    final filtered = widget.people.where((p) {
      if (query.isEmpty) return true;
      return textMatches(p.name, query) ||
          rifMatches(p.rif, query);
    }).toList();

    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        title: Text(widget.title),
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.white,
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(64),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 800),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: Focus(
                  onKeyEvent: (node, event) {
                    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return KeyEventResult.ignored;
                    if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
                      _move(filtered, 1);
                      return KeyEventResult.handled;
                    }
                    if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
                      _move(filtered, -1);
                      return KeyEventResult.handled;
                    }
                    return KeyEventResult.ignored;
                  },
                  child: TextField(
                  controller: _searchCtrl,
                  autofocus: true,
                  onEditingComplete: () {}, // Enter no le quita el cursor al buscador
                  onSubmitted: (_) {
                    if (filtered.isNotEmpty) _pick(filtered[_hi.clamp(0, filtered.length - 1)]);
                  },
                  onChanged: (_) => setState(() => _hi = 0),
                  decoration: InputDecoration(
                    hintText: 'Buscar por nombre o RIF...',
                    prefixIcon: const Icon(Icons.search_rounded),
                    suffixIcon: _searchCtrl.text.isNotEmpty
                        ? IconButton(
                            icon: const Icon(Icons.clear_rounded),
                            onPressed: () => setState(() => _searchCtrl.clear()),
                          )
                        : null,
                    filled: true,
                    fillColor: colorScheme.surfaceContainerHighest.withAlpha(80),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide.none,
                    ),
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  ),
                ),
                ),
              ),
            ),
          ),
        ),
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 800),
          child: filtered.isEmpty
          ? Center(
              child: Text(
                'No se encontraron resultados',
                style: TextStyle(color: colorScheme.onSurfaceVariant),
              ),
            )
          : ListView.builder(
              padding: const EdgeInsets.symmetric(vertical: 4),
              itemCount: filtered.length,
              itemBuilder: (context, index) {
                final person = filtered[index];
                final isSelected = person.id == _selectedId;
                final isHi = index == _hi.clamp(0, filtered.length - 1);
                return InkWell(
                  key: _rowKeys.putIfAbsent(person.id, GlobalKey.new),
                  onTap: () => _pick(person),
                  child: Container(
                    color: isHi ? colorScheme.primary.withOpacity(0.16) : (isSelected ? colorScheme.primary.withOpacity(0.08) : null),
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                    child: Row(
                      children: [
                        Container(
                          width: 36,
                          height: 36,
                          decoration: BoxDecoration(
                            color: colorScheme.primaryContainer,
                            shape: BoxShape.circle,
                          ),
                          alignment: Alignment.center,
                          child: Text(
                            _initials(person.name),
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: colorScheme.primary,
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                person.name,
                                style: TextStyle(
                                  fontWeight: FontWeight.w600,
                                  fontSize: 14,
                                  color: isSelected ? colorScheme.primary : Colors.black87,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                              if (person.rif != null && person.rif!.isNotEmpty)
                                Text(
                                  person.rif!,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: isSelected
                                        ? colorScheme.primary.withOpacity(0.8)
                                        : colorScheme.onSurfaceVariant,
                                  ),
                                ),
                            ],
                          ),
                        ),
                        if (isSelected)
                          Icon(Icons.check_circle_rounded, color: colorScheme.primary, size: 22),
                      ],
                    ),
                  ),
                );
              },
            ),
        ),
      ),
    );
  }
}
