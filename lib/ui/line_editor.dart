import 'package:material_ui/material_ui.dart';

import '../domain/article.dart';
import '../domain/document.dart';
import '../domain/document_math.dart';
import '../domain/money.dart';
import '../domain/quantity.dart';
import 'typeahead_field.dart';

/// Une ligne en cours de saisie : trois champs de texte. La quantité porte
/// l'unité (`150 kg`), lue par [parseQuantity].
class LineDraft {
  LineDraft({String qty = '', String designation = '', String price = ''})
    : qty = TextEditingController(text: qty),
      designation = TextEditingController(text: designation),
      price = TextEditingController(text: price);

  factory LineDraft.fromLine(DocLine l) => LineDraft(
    qty: formatQuantity(l.qtyHundredths, l.unit),
    designation: l.designation,
    price: plainAmount(l.unitPriceCents),
  );

  final Key key = UniqueKey();
  final TextEditingController qty, designation, price;

  String? _priceHint;
  String _priceSeen = '';
  String _qtySeen = '';
  VoidCallback? _onHint;
  VoidCallback? _listener;

  /// Remarque sous la quantité (unité de l'article non reprise) ; elle
  /// s'efface dès que la quantité est modifiée.
  String? get unitHint => _unitHint;
  String? _unitHint;

  set unitHint(String? hint) {
    if (hint == _unitHint) return;
    _unitHint = hint;
    _onHint?.call();
  }

  /// Remarque sous le prix (article dans une autre devise) ; elle s'efface
  /// dès que le prix est saisi.
  String? get priceHint => _priceHint;

  set priceHint(String? hint) {
    if (hint == _priceHint) return;
    _priceHint = hint;
    _onHint?.call();
  }

  String _signature = '';

  /// Une ligne où rien n'est saisi : elle est ignorée à l'enregistrement.
  bool get isBlank =>
      qty.text.trim().isEmpty &&
      designation.text.trim().isEmpty &&
      price.text.trim().isEmpty;

  String get _currentSignature =>
      '${qty.text}\u0000${designation.text}\u0000${price.text}';

  void dispose() {
    qty.dispose();
    designation.dispose();
    price.dispose();
  }
}

/// Ce qui empêche d'enregistrer une ligne, champ par champ.
class LineProblems {
  const LineProblems({this.qty, this.designation, this.price, this.total});

  final String? qty, designation, price, total;

  bool get any =>
      qty != null || designation != null || price != null || total != null;

  String? get first => qty ?? designation ?? price ?? total;
}

/// Message sur le prix unitaire saisi, ou `null` s'il est valide (strictement
/// positif : un prix nul est refusé).
String? unitPriceError(String input, Currency currency) {
  final text = input.replaceAll(RegExp(r'\s'), '');
  if (text.isEmpty) return 'Saisissez le prix unitaire.';
  final p = parseUnitPrice(text, currency);
  if (p != null) {
    return p == 0 ? 'Le prix unitaire doit être supérieur à zéro.' : null;
  }
  if (RegExp(r'^[-−]\d').hasMatch(text)) {
    return 'Le prix unitaire ne peut pas être négatif.';
  }
  if (unitPriceTooHigh(text)) {
    return 'Le prix dépasse le maximum autorisé '
        '(${formatMoney(maxAmountCents, currency)}).';
  }
  if (RegExp(r'^\d+[.,]\d{3,}$').hasMatch(text)) {
    return 'Deux décimales au maximum.';
  }
  return 'Prix invalide. Exemple : 1 250,50.';
}

/// Les défauts de [d] ; une ligne vide n'en a aucun.
LineProblems lineProblems(LineDraft d, Currency currency) {
  if (d.isBlank) return const LineProblems();
  final qErr = quantityError(d.qty.text);
  final pErr = unitPriceError(d.price.text, currency);
  final name = d.designation.text.trim();
  final dErr = name.isEmpty
      ? 'Saisissez la désignation.'
      : name.length > maxDesignationLength
      ? 'La désignation ne peut pas dépasser $maxDesignationLength caractères.'
      : null;
  String? tErr;
  if (qErr == null && pErr == null) {
    final q = parseQuantity(d.qty.text)!;
    final price = parseUnitPrice(d.price.text, currency)!;
    if (lineTotalCents(q.qtyHundredths, price) > maxAmountCents) {
      tErr =
          'Le montant de la ligne dépasse le maximum autorisé '
          '(${formatMoney(maxAmountCents, currency)}).';
    }
  }
  return LineProblems(qty: qErr, designation: dErr, price: pErr, total: tErr);
}

/// Total de la ligne en centimes si la quantité et le prix se lisent, même si
/// la désignation manque ; `null` sinon. Calcul du domaine, en entiers.
int? lineTotalOf(LineDraft d, Currency currency) {
  final q = parseQuantity(d.qty.text);
  final p = parseUnitPrice(d.price.text, currency);
  if (q == null || p == null) return null;
  return lineTotalCents(q.qtyHundredths, p);
}

/// La ligne du document, ou `null` si [d] est vide ou a un défaut.
DocLine? docLineOf(LineDraft d, Currency currency) {
  if (d.isBlank || lineProblems(d, currency).any) return null;
  final q = parseQuantity(d.qty.text)!;
  return DocLine(
    qtyHundredths: q.qtyHundredths,
    unit: q.unit,
    designation: d.designation.text.trim(),
    unitPriceCents: parseUnitPrice(d.price.text, currency)!,
  );
}

/// Les lignes d'un tableau en cours de saisie. Prévient ses écouteurs à chaque
/// ajout, retrait, déplacement et à chaque changement de texte (pas à un simple
/// déplacement du curseur).
class LinesController extends ChangeNotifier {
  LinesController({Iterable<DocLine> initial = const [], int blankRows = 0}) {
    for (final l in initial) {
      _adopt(LineDraft.fromLine(l));
    }
    for (var i = 0; i < blankRows; i++) {
      _adopt(LineDraft());
    }
  }

  final List<LineDraft> drafts = [];

  LineDraft _adopt(LineDraft d) {
    d._signature = d._currentSignature;
    d._priceSeen = d.price.text;
    d._qtySeen = d.qty.text;
    d._onHint = notifyListeners;
    void changed() {
      final now = d._currentSignature;
      if (now == d._signature) return;
      d._signature = now;
      if (d.price.text != d._priceSeen) {
        d._priceSeen = d.price.text;
        d._priceHint = null;
      }
      if (d.qty.text != d._qtySeen) {
        d._qtySeen = d.qty.text;
        d._unitHint = null;
      }
      notifyListeners();
    }

    d._listener = changed;
    d.qty.addListener(changed);
    d.designation.addListener(changed);
    d.price.addListener(changed);
    drafts.add(d);
    return d;
  }

  /// Ajoute une ligne vide à la fin.
  LineDraft add() {
    final d = _adopt(LineDraft());
    notifyListeners();
    return d;
  }

  /// Ajoute une ligne déjà prête (déplacement d'une autre rubrique).
  void addDraft(LineDraft d) {
    _adopt(d);
    notifyListeners();
  }

  void removeAt(int i) {
    drafts.removeAt(i).dispose();
    notifyListeners();
  }

  /// Retire la ligne sans la détruire : elle va dans une autre liste.
  LineDraft takeAt(int i) {
    final d = drafts.removeAt(i);
    final l = d._listener;
    if (l != null) {
      d.qty.removeListener(l);
      d.designation.removeListener(l);
      d.price.removeListener(l);
    }
    d._listener = null;
    d._onHint = null;
    notifyListeners();
    return d;
  }

  void move(int i, int delta) {
    final j = i + delta;
    if (j < 0 || j >= drafts.length) return;
    drafts.insert(j, drafts.removeAt(i));
    notifyListeners();
  }

  /// Les lignes lisibles, sans les lignes vides ni celles qui ont un défaut.
  List<DocLine> lines(Currency c) => [for (final d in drafts) ?docLineOf(d, c)];

  /// Lignes avec quelque chose de saisi.
  int get filled => drafts.where((d) => !d.isBlank).length;

  /// Premier défaut d'une ligne, ou `null`.
  String? firstProblem(Currency c) {
    for (final d in drafts) {
      final p = lineProblems(d, c).first;
      if (p != null) return p;
    }
    return null;
  }

  @override
  void dispose() {
    for (final d in drafts) {
      d.dispose();
    }
    drafts.clear();
    super.dispose();
  }
}

/// Remplit une ligne avec un article du répertoire : désignation, unité (dans
/// la quantité) et prix. Le prix n'est repris que dans la devise du document.
void applyArticle(LineDraft d, Article a, Currency documentCurrency) {
  d.designation.text = a.designation;
  final unit = a.unit.trim();
  final current = parseQuantity(d.qty.text);
  d.unitHint = null;
  final hundredths = current?.qtyHundredths ?? 100;
  if (unit.isNotEmpty) {
    // Une unité qui changerait la quantité lue (« 500 g » → 1 500 g) n'est
    // jamais écrite.
    final text = formatQuantity(hundredths, unit);
    final back = parseQuantity(text);
    if (back != null && back.qtyHundredths == hundredths && back.unit == unit) {
      d.qty.text = text;
    } else {
      if (current == null) d.qty.text = '1';
      d.unitHint =
          "L'unité « $unit » n'a pas été reprise : saisissez-la après la "
          'quantité.';
    }
  } else if (current != null) {
    // Un article sans unité efface l'unité de l'article précédent.
    d.qty.text = formatQuantity(current.qtyHundredths, '');
  }
  if (a.currency == documentCurrency) {
    d.priceHint = null;
    d.price.text = plainAmount(a.unitPriceCents);
  } else {
    d.priceHint =
        'Cet article est en ${a.currency.code} : saisissez le prix en '
        '${documentCurrency.code}.';
  }
}

/// Le tableau des lignes : une carte par ligne (quantité avec unité,
/// désignation avec propositions, prix, total).
class LineEditor extends StatelessWidget {
  const LineEditor({
    required this.controller,
    required this.currency,
    this.articles = const [],
    this.enabled = true,
    this.canAdd = true,
    this.keyPrefix = 'line',
    this.moveTargets = const [],
    this.onMoveTo,
    this.emptyHint = 'Aucune ligne. Ajoutez la première.',
    super.key,
  });

  final LinesController controller;
  final Currency currency;
  final List<Article> articles;
  final bool enabled;

  /// Faux quand le document a déjà [maxDocLines] lignes.
  final bool canAdd;

  /// Préfixe des clés des champs (`line-qty-0`, `s1-line-qty-0`…).
  final String keyPrefix;

  /// Rubriques où l'on peut envoyer une ligne (devis) : leur nom, dans l'ordre
  /// de [onMoveTo].
  final List<String> moveTargets;
  final void Function(int row, int target)? onMoveTo;
  final String emptyHint;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final drafts = controller.drafts;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (drafts.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  emptyHint,
                  key: Key('$keyPrefix-empty'),
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              ),
            for (var i = 0; i < drafts.length; i++)
              _LineRow(
                key: drafts[i].key,
                draft: drafts[i],
                index: i,
                count: drafts.length,
                currency: currency,
                articles: articles,
                enabled: enabled,
                keyPrefix: keyPrefix,
                moveTargets: moveTargets,
                controller: controller,
                onMoveTo: onMoveTo,
              ),
            if (enabled)
              Align(
                alignment: Alignment.centerLeft,
                child: Tooltip(
                  message: canAdd
                      ? 'Ajouter une ligne'
                      : 'Un document ne peut pas dépasser $maxDocLines lignes.',
                  child: TextButton.icon(
                    key: Key('$keyPrefix-add'),
                    style: TextButton.styleFrom(
                      minimumSize: const Size(48, 48),
                    ),
                    onPressed: canAdd ? controller.add : null,
                    icon: const Icon(Icons.add),
                    label: const Text('Ajouter une ligne'),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _LineRow extends StatelessWidget {
  const _LineRow({
    required super.key,
    required this.draft,
    required this.index,
    required this.count,
    required this.currency,
    required this.articles,
    required this.enabled,
    required this.keyPrefix,
    required this.moveTargets,
    required this.controller,
    required this.onMoveTo,
  });

  final LineDraft draft;
  final int index, count;
  final Currency currency;
  final List<Article> articles;
  final bool enabled;
  final String keyPrefix;
  final List<String> moveTargets;
  final LinesController controller;
  final void Function(int row, int target)? onMoveTo;

  @override
  Widget build(BuildContext context) {
    final problems = lineProblems(draft, currency);
    final total = lineTotalOf(draft, currency);
    final scale = MediaQuery.textScalerOf(context).scale(10) / 10;

    final qty = TextFormField(
      key: Key('$keyPrefix-qty-$index'),
      controller: draft.qty,
      enabled: enabled,
      textInputAction: TextInputAction.next,
      decoration: InputDecoration(
        labelText: 'Quantité',
        helperText: draft.unitHint ?? 'Ex. : 2,5 m',
        helperMaxLines: 3,
        errorText: problems.qty,
        errorMaxLines: 3,
        border: const OutlineInputBorder(),
      ),
    );
    final designation = TypeaheadField<Article>(
      key: Key('$keyPrefix-designation-$index'),
      controller: draft.designation,
      options: enabled ? articles : const [],
      labelOf: (a) => a.designation,
      onPicked: (a) => applyArticle(draft, a, currency),
      textInputAction: TextInputAction.next,
      decoration: InputDecoration(
        labelText: 'Désignation',
        errorText: problems.designation,
        errorMaxLines: 3,
        border: const OutlineInputBorder(),
        enabled: enabled,
      ),
    );
    final priceField = TextFormField(
      key: Key('$keyPrefix-price-$index'),
      controller: draft.price,
      enabled: enabled,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      textInputAction: TextInputAction.next,
      decoration: InputDecoration(
        labelText: 'Prix unitaire (${currency.code})',
        errorText: problems.price,
        errorMaxLines: 3,
        border: const OutlineInputBorder(),
      ),
    );
    final hint = draft.priceHint;
    final price = hint == null
        ? priceField
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              priceField,
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  hint,
                  key: Key('$keyPrefix-price-hint-$index'),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            ],
          );
    final totalText = Semantics(
      label: 'Total de la ligne',
      child: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.centerRight,
        child: Text(
          total == null ? '—' : formatMoney(total, currency),
          key: Key('$keyPrefix-total-$index'),
          style: Theme.of(context).textTheme.titleSmall
              ?.copyWith(fontWeight: FontWeight.bold),
        ),
      ),
    );
    final actions = enabled
        ? _actions(context)
        : const <Widget>[SizedBox.shrink()];

    return Card(
      margin: const EdgeInsets.symmetric(vertical: 4),
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: LayoutBuilder(
          builder: (context, c) {
            final wide = c.maxWidth >= 760 && scale <= 1.3;
            final body = wide
                ? Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(width: 130, child: qty),
                      const SizedBox(width: 8),
                      Expanded(flex: 3, child: designation),
                      const SizedBox(width: 8),
                      SizedBox(width: 150, child: price),
                      const SizedBox(width: 8),
                      SizedBox(
                        width: 120,
                        height: 56,
                        child: Align(
                          alignment: Alignment.centerRight,
                          child: totalText,
                        ),
                      ),
                      ...actions,
                    ],
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      designation,
                      const SizedBox(height: 8),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(child: qty),
                          const SizedBox(width: 8),
                          Expanded(child: price),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          Expanded(child: totalText),
                          ...actions,
                        ],
                      ),
                    ],
                  );
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                body,
                if (problems.total != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      problems.total!,
                      key: Key('$keyPrefix-total-error-$index'),
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }

  List<Widget> _actions(BuildContext context) => [
    IconButton(
      key: Key('$keyPrefix-up-$index'),
      tooltip: 'Monter la ligne ${index + 1}',
      onPressed: index == 0 ? null : () => controller.move(index, -1),
      icon: const Icon(Icons.arrow_upward),
    ),
    IconButton(
      key: Key('$keyPrefix-down-$index'),
      tooltip: 'Descendre la ligne ${index + 1}',
      onPressed: index == count - 1 ? null : () => controller.move(index, 1),
      icon: const Icon(Icons.arrow_downward),
    ),
    if (moveTargets.isNotEmpty && onMoveTo != null)
      PopupMenuButton<int>(
        key: Key('$keyPrefix-moveto-$index'),
        tooltip: 'Déplacer la ligne ${index + 1} vers une autre rubrique',
        icon: const Icon(Icons.drive_file_move_outline),
        onSelected: (target) => onMoveTo!(index, target),
        itemBuilder: (_) => [
          for (var t = 0; t < moveTargets.length; t++)
            PopupMenuItem<int>(
              key: Key('$keyPrefix-moveto-$index-$t'),
              value: t,
              child: Text(moveTargets[t]),
            ),
        ],
      ),
    IconButton(
      key: Key('$keyPrefix-remove-$index'),
      tooltip: 'Supprimer la ligne ${index + 1}',
      onPressed: () => controller.removeAt(index),
      icon: const Icon(Icons.delete_outline),
    ),
  ];
}
