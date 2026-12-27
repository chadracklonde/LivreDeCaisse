import 'budget.dart' show isSpending;
import 'categories.dart';
import 'money.dart';
import 'operation.dart';
import 'report.dart';

/// Mois comparés par l'analyse, le mois choisi compris.
const analysisMonths = 6;

/// Parts montrées une à une ; le reste est réuni dans [otherShares].
const _namedShares = 5;

/// [CategoryShare.categoryId] des catégories réunies ; ce n'est pas la
/// catégorie « Autre ».
const otherShares = 'autres';

/// Entrées et sorties d'un mois, dans une devise.
class MonthPoint {
  const MonthPoint(this.year, this.month, this.incomeCents, this.expenseCents);

  final int year, month, incomeCents, expenseCents;
}

/// Part d'une catégorie dans les dépenses d'un mois.
class CategoryShare {
  const CategoryShare(this.categoryId, this.cents, this.percent);

  final String categoryId;
  final int cents, percent;
}

/// Période à lire pour analyser [month] : elle commence cinq mois avant, et va
/// jusqu'à [today] si le mois est passé. Un paiement annulé depuis est alors
/// reconnu ; ces opérations se lisent de toute façon pour un rapport.
ReportPeriod analysisPeriod(int year, int month, DateTime today) {
  final last = DateTime.utc(year, month + 1, 0);
  return ReportPeriod.custom(
    DateTime.utc(year, month - analysisMonths + 1),
    today.isAfter(last) ? today : last,
  );
}

/// Opérations actives du mois.
List<Operation> monthOperations(BookReport report, int year, int month) => [
  for (final r in report.rows)
    if (r.op.date.year == year && r.op.date.month == month) r.op,
];

/// Les six premiers mois de [sixMonths] ([analysisPeriod]), dans l'ordre, mois
/// vides compris.
///
/// Ni transferts ni changes. Un paiement de facture annulé ne compte nulle part :
/// ni son entrée, ni la sortie qui la rend, même un autre mois.
List<MonthPoint> monthPoints(BookReport sixMonths, Currency c) {
  final cancelled = {
    for (final r in sixMonths.rows)
      if (r.op.kind == OpKind.sortie) ?r.op.paymentId,
  };
  bool isIncome(Operation o) =>
      o.kind == OpKind.entree &&
      o.status == OpStatus.active &&
      o.transferId == null &&
      !cancelled.contains(o.paymentId);

  final from = sixMonths.period.from;
  return [
    for (var i = 0; i < analysisMonths; i++)
      () {
        final month = DateTime.utc(from.year, from.month + i);
        var income = 0, expense = 0;
        for (final o in monthOperations(sixMonths, month.year, month.month)) {
          if (o.currency != c) continue;
          if (isIncome(o)) income += o.amountCents;
          if (isSpending(o)) expense += o.amountCents;
        }
        return MonthPoint(month.year, month.month, income, expense);
      }(),
  ];
}

/// Dépenses du mois par catégorie, de la plus grande à la plus petite : cinq,
/// puis [otherShares]. Vide sans dépense.
///
/// Les pourcentages, arrondis vers le bas, font 100 : la plus grande part reçoit
/// ce qui manque.
List<CategoryShare> expenseShares(
  BookReport report,
  int year,
  int month,
  Currency c,
) {
  // Dans l'ordre des catégories ; une catégorie inconnue (d'une version future)
  // est rangée dans « Autre ».
  final sums = {for (final k in categories) k.id: 0};
  for (final o in monthOperations(report, year, month)) {
    if (o.currency != c || !isSpending(o)) continue;
    final id = sums.containsKey(o.categoryId) ? o.categoryId : 'autre';
    sums[id] = sums[id]! + o.amountCents;
  }
  final rank = {for (final (i, k) in categories.indexed) k.id: i};
  final sorted = [...sums.entries.where((e) => e.value > 0)]
    ..sort((a, b) {
      final bySum = b.value.compareTo(a.value);
      return bySum != 0 ? bySum : rank[a.key]!.compareTo(rank[b.key]!);
    });
  if (sorted.isEmpty) return const [];

  int total(Iterable<MapEntry<String, int>> l) =>
      l.fold(0, (n, e) => n + e.value);
  final all = total(sorted);
  final shown = [
    ...sorted.take(_namedShares),
    if (sorted.length > _namedShares)
      MapEntry(otherShares, total(sorted.skip(_namedShares))),
  ];
  final percents = [for (final e in shown) e.value * 100 ~/ all];
  var largest = 0;
  for (var i = 1; i < shown.length; i++) {
    if (shown[i].value > shown[largest].value) largest = i;
  }
  percents[largest] += 100 - percents.fold(0, (a, b) => a + b);
  return [
    for (final (i, e) in shown.indexed)
      CategoryShare(e.key, e.value, percents[i]),
  ];
}
