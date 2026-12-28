import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../domain/document_ops.dart';

/// Champ de texte avec propositions : chaque proposition est filtrée par
/// [foldText] (casse et accents ignorés) sur [labelOf]. Choisir une
/// proposition remplit le champ et appelle [onPicked] une seule fois ; le texte
/// libre reste valide et n'appelle rien.
///
/// Au clavier, aucune proposition n'est choisie d'office : Entrée valide le
/// texte tel quel, sans rien choisir, tant que la personne n'a pas utilisé les
/// flèches. La première flèche bas ou haut surligne la première proposition,
/// les suivantes se déplacent ; Entrée choisit alors la proposition surlignée.
class TypeaheadField<T extends Object> extends StatefulWidget {
  const TypeaheadField({
    required this.controller,
    required this.options,
    required this.labelOf,
    required this.onPicked,
    this.decoration = const InputDecoration(),
    this.focusNode,
    this.validator,
    this.onTextEdited,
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

  /// Appelé UNIQUEMENT pour le texte tapé ou effacé par la personne, jamais
  /// quand un choix écrit son libellé dans le champ. Avec [onPicked] : saisie
  /// libre = `onTextEdited`, choix explicite = `onPicked`.
  final ValueChanged<String>? onTextEdited;
  final TextInputAction? textInputAction;

  /// Nombre maximal de propositions affichées.
  final int maxSuggestions;

  @override
  State<TypeaheadField<T>> createState() => _TypeaheadFieldState<T>();
}

class _TypeaheadFieldState<T extends Object> extends State<TypeaheadField<T>> {
  FocusNode? _ownFocus;

  /// Vrai quand la personne a navigué dans les propositions avec les flèches.
  bool _navigated = false;

  /// Posée sur la liste des propositions : là seulement quand elle est à l'écran.
  final _list = GlobalKey();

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

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final k = event.logicalKey;
    // Échap ferme la liste avant de fermer le formulaire.
    if (k == LogicalKeyboardKey.escape && _list.currentContext != null) {
      Actions.maybeInvoke(node.context!, const DismissIntent());
      return KeyEventResult.handled;
    }
    final arrow =
        k == LogicalKeyboardKey.arrowDown || k == LogicalKeyboardKey.arrowUp;
    if (!arrow || _matches(widget.controller.value).isEmpty) {
      return KeyEventResult.ignored;
    }
    if (!_navigated) {
      // Premier appui : on surligne la première proposition sans la quitter.
      setState(() => _navigated = true);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) => RawAutocomplete<T>(
        textEditingController: widget.controller,
        focusNode: _focus,
        displayStringForOption: widget.labelOf,
        optionsBuilder: _matches,
        onSelected: (o) {
          _navigated = false;
          widget.onPicked(o);
        },
        fieldViewBuilder: (context, controller, focusNode, onSubmitted) =>
            Focus(
              onKeyEvent: _onKey,
              child: TextFormField(
                controller: controller,
                focusNode: focusNode,
                decoration: widget.decoration,
                validator: widget.validator,
                onChanged: (text) {
                  _navigated = false;
                  widget.onTextEdited?.call(text);
                },
                textInputAction: widget.textInputAction,
                // Entrée ne choisit que si la personne a navigué aux flèches.
                onFieldSubmitted: (_) {
                  if (_navigated) onSubmitted();
                  _navigated = false;
                },
              ),
            ),
        optionsViewBuilder: (context, onSelected, options) {
          final list = options.toList();
          final highlighted = AutocompleteHighlightedOption.of(context);
          return Align(
            key: _list,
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
                        selected: _navigated && i == highlighted,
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
