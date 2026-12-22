import 'package:material_ui/material_ui.dart';

import '../domain/article.dart';
import '../domain/document.dart';
import '../domain/document_math.dart';
import '../domain/money.dart';
import 'line_editor.dart';

/// Lettre de la rubrique [i] : A, B, … Z.
String sectionLetter(int i) => String.fromCharCode(65 + i);

/// Une rubrique de devis en cours de saisie.
class SectionDraft {
  SectionDraft({
    String name = '',
    Iterable<DocLine> items = const [],
    int blankRows = 0,
  }) : name = TextEditingController(text: name),
       lines = LinesController(initial: items, blankRows: blankRows);

  final Key key = UniqueKey();
  final TextEditingController name;
  final LinesController lines;

  String _nameSeen = '';

  /// Rien de saisi : ni nom, ni article.
  bool get isPristine => name.text.trim().isEmpty && lines.filled == 0;

  void dispose() {
    name.dispose();
    lines.dispose();
  }
}

/// Les rubriques d'un devis, au plus [maxQuoteSections].
class SectionsController extends ChangeNotifier {
  SectionsController({
    Iterable<QuoteSection> initial = const [],
    bool startWithOne = false,
  }) {
    for (final s in initial) {
      _adopt(SectionDraft(name: s.name, items: s.items));
    }
    if (startWithOne && sections.isEmpty) {
      _adopt(SectionDraft(blankRows: 1));
    }
  }

  final List<SectionDraft> sections = [];

  SectionDraft _adopt(SectionDraft s) {
    s._nameSeen = s.name.text;
    s.name.addListener(() {
      if (s.name.text == s._nameSeen) return;
      s._nameSeen = s.name.text;
      notifyListeners();
    });
    s.lines.addListener(notifyListeners);
    sections.add(s);
    return s;
  }

  /// Nombre de lignes de toutes les rubriques (vides comprises).
  int get totalLines => sections.fold(0, (n, s) => n + s.lines.drafts.length);

  bool get canAddSection => sections.length < maxQuoteSections;

  void add() {
    if (!canAddSection) return;
    _adopt(SectionDraft(blankRows: 1));
    notifyListeners();
  }

  void removeAt(int i) {
    sections.removeAt(i).dispose();
    notifyListeners();
  }

  void move(int i, int delta) {
    final j = i + delta;
    if (j < 0 || j >= sections.length) return;
    sections.insert(j, sections.removeAt(i));
    notifyListeners();
  }

  /// Envoie la ligne [row] de la rubrique [from] à la fin de la rubrique [to].
  void moveLine(int from, int row, int to) {
    if (from == to) return;
    final d = sections[from].lines.takeAt(row);
    sections[to].lines.addDraft(d);
  }

  /// Défaut du nom de la rubrique [i] : vide (refusé : le PDF n'imprimerait
  /// aucun titre) ou trop long.
  String? nameProblem(int i) {
    final name = sections[i].name.text.trim();
    if (name.isEmpty) return 'Donnez un nom à la rubrique ${sectionLetter(i)}.';
    if (name.length > maxSectionNameLength) {
      return 'Le nom de la rubrique ne peut pas dépasser '
          '$maxSectionNameLength caractères.';
    }
    return null;
  }

  /// Rubrique sans aucun article.
  String? emptyProblem(int i) => sections[i].lines.filled == 0
      ? 'La rubrique ${sectionLetter(i)} est vide : ajoutez un article ou '
            'supprimez-la.'
      : null;

  /// Défaut de la rubrique [i] (nom, vide, lignes), ou `null`.
  String? sectionProblem(int i, Currency c) =>
      nameProblem(i) ?? emptyProblem(i) ?? sections[i].lines.firstProblem(c);

  /// Premier défaut de l'ensemble, ou `null`.
  String? firstProblem(Currency c) {
    if (sections.isEmpty) {
      return 'Ajoutez au moins une rubrique avec un article.';
    }
    for (var i = 0; i < sections.length; i++) {
      final p = sectionProblem(i, c);
      if (p != null) return p;
    }
    return null;
  }

  /// Les rubriques lisibles : noms rognés, lignes sans les lignes vides.
  List<QuoteSection> build(Currency c) => [
    for (final s in sections)
      QuoteSection(name: s.name.text.trim(), items: s.lines.lines(c)),
  ];

  /// Total général en centimes (calcul du domaine, en entiers).
  int totalCents(Currency c) =>
      build(c).fold(0, (sum, s) => sum + s.subtotalCents);

  @override
  void dispose() {
    for (final s in sections) {
      s.dispose();
    }
    sections.clear();
    super.dispose();
  }
}

/// Rubriques d'un devis : nom, articles, sous-total de chacune et
/// « TOTAL GÉNÉRAL ».
class QuoteSectionsEditor extends StatelessWidget {
  const QuoteSectionsEditor({
    required this.controller,
    required this.currency,
    this.articles = const [],
    this.enabled = true,
    super.key,
  });

  final SectionsController controller;
  final Currency currency;
  final List<Article> articles;
  final bool enabled;

  Future<void> _remove(BuildContext context, int i) async {
    final s = controller.sections[i];
    if (s.lines.filled > 0) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (_) => AlertDialog(
          title: Text('Supprimer la rubrique ${sectionLetter(i)} ?'),
          content: Text(
            s.lines.filled == 1
                ? 'Son article sera supprimé avec elle.'
                : 'Ses ${s.lines.filled} articles seront supprimés avec elle.',
          ),
          actions: [
            TextButton(
              key: const Key('section-remove-cancel'),
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Garder'),
            ),
            FilledButton(
              key: const Key('section-remove-confirm'),
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Supprimer'),
            ),
          ],
        ),
      );
      if (ok != true) return;
    }
    // L'index a pu changer pendant la question.
    final now = controller.sections.indexOf(s);
    if (now >= 0) controller.removeAt(now);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final sections = controller.sections;
        final theme = Theme.of(context);
        final labels = [
          for (var i = 0; i < sections.length; i++)
            sections[i].name.text.trim().isEmpty
                ? 'Rubrique ${sectionLetter(i)}'
                : '${sectionLetter(i)}. ${sections[i].name.text.trim()}',
        ];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (sections.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  'Aucune rubrique. Ajoutez la première.',
                  key: const Key('sections-empty'),
                  style: theme.textTheme.bodyMedium,
                ),
              ),
            for (var i = 0; i < sections.length; i++)
              _SectionCard(
                key: sections[i].key,
                index: i,
                count: sections.length,
                draft: sections[i],
                controller: controller,
                currency: currency,
                articles: articles,
                enabled: enabled,
                moveTargets: [
                  for (var t = 0; t < labels.length; t++)
                    if (t != i) labels[t],
                ],
                targetIndexes: [
                  for (var t = 0; t < labels.length; t++)
                    if (t != i) t,
                ],
                onRemove: () => _remove(context, i),
              ),
            if (enabled)
              Align(
                alignment: Alignment.centerLeft,
                child: Tooltip(
                  message: controller.canAddSection
                      ? 'Ajouter une rubrique'
                      : 'Un devis ne peut pas dépasser $maxQuoteSections '
                            'rubriques.',
                  child: TextButton.icon(
                    key: const Key('section-add'),
                    style: TextButton.styleFrom(
                      minimumSize: const Size(48, 48),
                    ),
                    onPressed: controller.canAddSection ? controller.add : null,
                    icon: const Icon(Icons.add),
                    label: const Text('Ajouter une rubrique'),
                  ),
                ),
              ),
            const Divider(),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: [
                  Text(
                    'TOTAL GÉNÉRAL',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerRight,
                      child: Text(
                        formatMoney(controller.totalCents(currency), currency),
                        key: const Key('quote-grand-total'),
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

class _SectionCard extends StatelessWidget {
  const _SectionCard({
    required super.key,
    required this.index,
    required this.count,
    required this.draft,
    required this.controller,
    required this.currency,
    required this.articles,
    required this.enabled,
    required this.moveTargets,
    required this.targetIndexes,
    required this.onRemove,
  });

  final int index, count;
  final SectionDraft draft;
  final SectionsController controller;
  final Currency currency;
  final List<Article> articles;
  final bool enabled;
  final List<String> moveTargets;
  final List<int> targetIndexes;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final letter = sectionLetter(index);
    // Une rubrique encore vierge ne crie pas : le résumé du formulaire la cite.
    final nameError = draft.isPristine ? null : controller.nameProblem(index);
    final emptyError = draft.isPristine || nameError != null
        ? null
        : controller.emptyProblem(index);
    final subtotal = draft.lines
        .lines(currency)
        .fold(0, (sum, l) => sum + l.totalCents);

    final nameField = TextFormField(
      key: Key('section-name-$index'),
      controller: draft.name,
      enabled: enabled,
      textInputAction: TextInputAction.next,
      decoration: InputDecoration(
        labelText: 'Nom de la rubrique $letter',
        errorText: nameError,
        errorMaxLines: 3,
        border: const OutlineInputBorder(),
      ),
    );
    final actions = <Widget>[
      IconButton(
        key: Key('section-up-$index'),
        tooltip: 'Monter la rubrique $letter',
        onPressed: index == 0 ? null : () => controller.move(index, -1),
        icon: const Icon(Icons.keyboard_arrow_up),
      ),
      IconButton(
        key: Key('section-down-$index'),
        tooltip: 'Descendre la rubrique $letter',
        onPressed: index == count - 1 ? null : () => controller.move(index, 1),
        icon: const Icon(Icons.keyboard_arrow_down),
      ),
      IconButton(
        key: Key('section-remove-$index'),
        tooltip: 'Supprimer la rubrique $letter',
        onPressed: onRemove,
        icon: const Icon(Icons.delete_outline),
      ),
    ];

    return Card(
      key: Key('section-$index'),
      margin: const EdgeInsets.symmetric(vertical: 6),
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (enabled)
              Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  ConstrainedBox(
                    constraints: const BoxConstraints(
                      minWidth: 200,
                      maxWidth: 520,
                    ),
                    child: nameField,
                  ),
                  ...actions,
                ],
              )
            else
              nameField,
            if (emptyError != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  emptyError,
                  key: Key('section-error-$index'),
                  style: TextStyle(color: theme.colorScheme.error),
                ),
              ),
            const SizedBox(height: 4),
            LineEditor(
              controller: draft.lines,
              currency: currency,
              articles: articles,
              enabled: enabled,
              canAdd: controller.totalLines < maxDocLines,
              keyPrefix: 's$index-line',
              moveTargets: moveTargets,
              onMoveTo: (row, t) =>
                  controller.moveLine(index, row, targetIndexes[t]),
              emptyHint: 'Aucun article. Ajoutez le premier.',
            ),
            Align(
              alignment: Alignment.centerRight,
              child: Text(
                'Sous-total $letter : ${formatMoney(subtotal, currency)}',
                key: Key('section-subtotal-$index'),
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
