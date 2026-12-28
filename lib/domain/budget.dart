import 'categories.dart';
import 'money.dart';
import 'operation.dart';
import 'strict_reader.dart';

/// Années acceptées par les règles (`isBudgetShape`).
const minBudgetYear = 2000, maxBudgetYear = 2099;

/// Dépense prévue dans un livre, pour un mois, une catégorie et une devise
/// (`books/{b}/budgets/{id}`). La dépasser prévient, et n'empêche rien.
class Budget {
  const Budget({
    required this.bookId,
    required this.year,
    required this.month,
    required this.categoryId,
    required this.currency,
    required this.amountCents,
    required this.updatedByUid,
    required this.updatedByName,
    required this.updatedAt,
  });

  final String bookId, categoryId;
  final int year, month, amountCents;
  final Currency currency;

  /// Dernier auteur, et l'heure de son appareil en millisecondes : un budget
  /// n'écrit pas au journal.
  final String updatedByUid, updatedByName;
  final int updatedAt;

  /// `2026-12-loyerLocaux-USD` : jamais deux budgets pour la même chose. Les
  /// règles le comparent aux champs.
  String get id =>
      '$year-${'$month'.padLeft(2, '0')}-$categoryId-${currency.code}';

  /// Document Firestore (sans `bookId`, porté par le chemin).
  Map<String, Object?> toMap() => {
    'year': year,
    'month': month,
    'categoryId': categoryId,
    'currency': currency.code,
    'amountCents': amountCents,
    'updatedByUid': updatedByUid,
    'updatedByName': updatedByName,
    'updatedAt': updatedAt,
  };

  /// Lecture stricte : clé inconnue ou manquante, type ou valeur inattendus
  /// lèvent un [ArgumentError].
  factory Budget.fromMap(String bookId, Map<String, Object?> map) {
    final r = StrictReader(map, 'budget');
    final budget = Budget(
      bookId: bookId,
      year: r.read('year'),
      month: r.read('month'),
      categoryId: categoryById(r.read('categoryId')).id,
      currency: Currency.fromCode(r.read('currency')),
      amountCents: r.read('amountCents'),
      updatedByUid: r.read('updatedByUid'),
      updatedByName: r.read('updatedByName'),
      updatedAt: r.read('updatedAt'),
    );
    r.done();
    return budget;
  }
}

/// Où en est un budget : [near] dès 80 %, [over] au-delà de 100 %.
enum BudgetLevel { ok, near, over }

/// Un budget et ce qui en est dépensé.
class BudgetUse {
  const BudgetUse(this.budget, this.spentCents);

  final Budget budget;
  final int spentCents;

  /// Négatif une fois le budget dépassé.
  int get leftCents => budget.amountCents - spentCents;

  /// Arrondi vers le bas : 79,99 % n'affiche pas 80. Pour savoir si le budget
  /// est dépassé, voir [level].
  int get percent => spentCents * 100 ~/ budget.amountCents;

  BudgetLevel get level => leftCents < 0
      ? BudgetLevel.over
      : spentCents * 100 >= budget.amountCents * 80
      ? BudgetLevel.near
      : BudgetLevel.ok;
}

/// Vrai si [o] est une dépense : une sortie active, remboursements de dettes
/// compris, sans transferts ni changes. L'annulation d'un paiement de facture
/// rend une recette : ce n'est pas une dépense.
bool isSpending(Operation o) =>
    o.kind == OpKind.sortie &&
    o.status == OpStatus.active &&
    o.transferId == null &&
    o.paymentId == null;

/// Dépenses ([isSpending]) de [month] dans [categoryId] et [c].
int spentCents(Iterable<Operation> month, String categoryId, Currency c) =>
    month
        .where(
          (o) => isSpending(o) && o.categoryId == categoryId && o.currency == c,
        )
        .fold(0, (sum, o) => sum + o.amountCents);

/// Où en est chaque budget d'après les opérations de son mois : dépassés
/// d'abord, puis presque atteints ; l'ordre de [budgets] est gardé ensuite.
List<BudgetUse> budgetUses(List<Budget> budgets, List<Operation> month) {
  final uses = [
    for (final b in budgets)
      BudgetUse(b, spentCents(month, b.categoryId, b.currency)),
  ];
  return [
    for (final level in BudgetLevel.values.reversed)
      ...uses.where((u) => u.level == level),
  ];
}
