import 'package:material_ui/material_ui.dart';

import '../domain/document_ops.dart';

/// Champ de texte avec propositions : chaque proposition est filtrée par
/// [foldText] (casse et accents ignorés) sur [labelOf]. Choisir une
/// proposition remplit le champ et appelle [onPicked] une seule fois ; le texte
/// libre reste valide et n'appelle rien.
///
/// Au clavier, la première proposition est surlignée : la flèche bas et la
/// flèche haut changent la sélection, Entrée choisit la proposition surlignée.
class TypeaheadField<T extends Object> extends StatefulWidget {
  const TypeaheadField({
    required this.controller,
    required this.options,
    required this.labelOf,
    required this.onPicked,
    this.decoration = const InputDecoration(),
    this.focusNode,
    this.validator,
    this.onChanged,
    this.textInputAction,
    this.maxSuggestions = 6,
    super.key,
  });

  final TextEditingController controller;
  final List<T> options;
  final String Function(T option) labelOf;
  final ValueChanged<T> onPicked;
  final InputDecoration decoration;
  final FocusNode? focusNode;
  final FormFieldValidator<String>? validator;
  final ValueChanged<String>? onChanged;
  final TextInputAction? textInputAction;

  /// Nombre maximal de propositions affichées.
  final int maxSuggestions;

  @override
  State<TypeaheadField<T>> createState() => _TypeaheadFieldState<T>();
}

class _TypeaheadFieldState<T extends Object> extends State<TypeaheadField<T>> {
  FocusNode? _ownFocus;

  FocusNode get _focus => widget.focusNode ?? (_ownFocus ??= FocusNode());

  @override
  void dispose() {
    _ownFocus?.dispose();
    super.dispose();
  }

  Iterable<T> _matches(TextEditingValue value) {
    final q = foldText(value.text.trim());
    if (q.isEmpty) return Iterable<T>.empty();
    return widget.options
        .where((o) => foldText(widget.labelOf(o)).contains(q))
        .take(widget.maxSuggestions);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) => RawAutocomplete<T>(
        textEditingController: widget.controller,
        focusNode: _focus,
        displayStringForOption: widget.labelOf,
        optionsBuilder: _matches,
        onSelected: widget.onPicked,
        fieldViewBuilder: (context, controller, focusNode, onSubmitted) =>
            TextFormField(
              controller: controller,
              focusNode: focusNode,
              decoration: widget.decoration,
              validator: widget.validator,
              onChanged: widget.onChanged,
              textInputAction: widget.textInputAction,
              onFieldSubmitted: (_) => onSubmitted(),
            ),
        optionsViewBuilder: (context, onSelected, options) {
          final list = options.toList();
          final highlighted = AutocompleteHighlightedOption.of(context);
          return Align(
            alignment: Alignment.topLeft,
            child: Material(
              elevation: 4,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: 280,
                  maxWidth: constraints.maxWidth,
                ),
                child: ListView(
                  shrinkWrap: true,
                  padding: EdgeInsets.zero,
                  children: [
                    for (var i = 0; i < list.length; i++)
                      ListTile(
                        key: Key('typeahead-option-$i'),
                        selected: i == highlighted,
                        minVerticalPadding: 8,
                        title: Text(widget.labelOf(list[i])),
                        onTap: () => onSelected(list[i]),
                      ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
