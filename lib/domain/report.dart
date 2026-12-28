import 'book.dart';
import 'money.dart';
import 'month_labels.dart';
import 'operation.dart';

/// Période d'un rapport, en jours du calendrier : [from] compris, [end] exclu,
/// tous deux à minuit UTC comme `Operation.date`.
class ReportPeriod {
  const ReportPeriod._(this.from, this.end, this.label, this.fileSlug);

  factory ReportPeriod.day(DateTime day) {
    final from = dayStart(day);
    return ReportPeriod._(from, _nextDay(from), _dayLabel(from), _slug(from));
  }

  factory ReportPeriod.month(int year, int month) {
    final (:from, :to) = monthRange(year, month);
    return ReportPeriod._(
      from,
      to,
      '${monthNames[from.month - 1]} ${from.year}',
      _slug(from).substring(0, 7),
    );
  }

  factory ReportPeriod.year(int year) => ReportPeriod._(
    DateTime.utc(year),
    DateTime.utc(year + 1),
    'année $year',
    '$year',
  );

  /// Du jour [first] au jour [last], compris.
  factory ReportPeriod.custom(DateTime first, DateTime last) {
    final from = dayStart(first), to = dayStart(last);
    if (to.isBefore(from)) {
      throw ArgumentError.value(last, 'last', 'Fin avant le début');
    }
    final start = from.year == to.year
        ? '${from.day} ${monthNames[from.month - 1]}'
        : _dayLabel(from);
    return ReportPeriod._(
      from,
      _nextDay(to),
      'du $start au ${_dayLabel(to)}',
      '${_slug(from)}_${_slug(to)}',
    );
  }

  final DateTime from, end;

  /// Période en français : `décembre 2026`, `du 1 mars au 15 mars 2026`.
  final String label;

  /// Période dans un nom de fichier : `2026-12`, `2026-03-01_2026-03-15`.
  final String fileSlug;

  bool contains(DateTime day) {
    final d = dayStart(day);
    return !d.isBefore(from) && d.isBefore(end);
  }

  static DateTime _nextDay(DateTime d) =>
      DateTime.utc(d.year, d.month, d.day + 1);

  static String _dayLabel(DateTime d) =>
      '${d.day} ${monthNames[d.month - 1]} ${d.year}';

  static String _slug(DateTime d) => d.toIso8601String().substring(0, 10);
}

/// Totaux d'une devise sur une période, en centimes. L'ouverture et la clôture
/// peuvent être négatives ; les mouvements sont sans signe.
class CurrencyTotals {
  const CurrencyTotals({
    this.openingCents = 0,
    this.incomeCents = 0,
    this.expenseCents = 0,
    this.transferInCents = 0,
    this.transferOutCents = 0,
    this.changeInCents = 0,
    this.changeOutCents = 0,
  });

  final int openingCents, incomeCents, expenseCents;
  final int transferInCents, transferOutCents, changeInCents, changeOutCents;

  int get closingCents =>
      openingCents +
      incomeCents -
      expenseCents +
      transferInCents -
      transferOutCents +
      changeInCents -
      changeOutCents;

  /// Vrai si tout est à zéro, ouverture comprise.
  bool get isEmpty =>
      openingCents == 0 &&
      incomeCents == 0 &&
      expenseCents == 0 &&
      transferInCents == 0 &&
      transferOutCents == 0 &&
      changeInCents == 0 &&
      changeOutCents == 0;

  CurrencyTotals operator +(CurrencyTotals o) => CurrencyTotals(
    openingCents: openingCents + o.openingCents,
    incomeCents: incomeCents + o.incomeCents,
    expenseCents: expenseCents + o.expenseCents,
    transferInCents: transferInCents + o.transferInCents,
    transferOutCents: transferOutCents + o.transferOutCents,
    changeInCents: changeInCents + o.changeInCents,
    changeOutCents: changeOutCents + o.changeOutCents,
  );
}

/// Opération d'un rapport et soldes du livre juste après elle.
class ReportRow {
  const ReportRow(
    this.op, {
    required this.balanceUsdCents,
    required this.balanceCdfCents,
  });

  final Operation op;
  final int balanceUsdCents, balanceCdfCents;
}

/// Rapport d'un livre sur une période.
class BookReport {
  const BookReport({
    required this.book,
    required this.period,
    required this.totals,
    required this.rows,
    required this.expenses,
    required this.income,
    required this.deletedCount,
    required this.partial,
  });

  final Book book;
  final ReportPeriod period;

  /// Toujours les deux devises, jamais additionnées.
  final Map<Currency, CurrencyTotals> totals;

  /// Opérations actives, par date, puis saisie, puis identifiant.
  final List<ReportRow> rows;

  /// Sorties et entrées par `categoryId`, hors transferts et changes.
  final Map<String, Map<Currency, int>> expenses, income;

  /// Opérations supprimées de la période, absentes de [rows].
  final int deletedCount;

  /// Vrai si les données lues sont peut-être incomplètes.
  final bool partial;
}

/// Calcule le rapport de [book] sur [period].
///
/// Aucun solde passé n'est stocké : l'ouverture part du solde actuel et retire
/// l'effet de tout ce qui a suivi. [sinceFrom] doit donc contenir **toutes** les
/// opérations datées de `period.from` ou après, même au-delà de `period.end`.
/// Celles d'avant `period.from` sont ignorées.
BookReport buildBookReport(
  Book book,
  List<Operation> sinceFrom,
  ReportPeriod period, {
  bool partial = false,
}) {
  final balance = {for (final c in Currency.values) c: book.balanceIn(c)};
  final active = <Operation>[];
  var deletedCount = 0;
  for (final op in sinceFrom) {
    if (op.date.isBefore(period.from)) continue;
    final inPeriod = period.contains(op.date);
    if (op.status == OpStatus.deleted) {
      if (inPeriod) deletedCount++;
      continue;
    }
    for (final c in Currency.values) {
      balance[c] = balance[c]! - op.effectCents(c);
    }
    if (inPeriod) active.add(op);
  }
  active.sort(_byDate);

  // Ici, `balance` est l'ouverture ; il avance ensuite ligne par ligne.
  final totals = {
    for (final c in Currency.values)
      c: CurrencyTotals(openingCents: balance[c]!),
  };
  final expenses = <String, Map<Currency, int>>{};
  final income = <String, Map<Currency, int>>{};
  final rows = <ReportRow>[];
  for (final op in active) {
    for (final c in Currency.values) {
      final effect = op.effectCents(c);
      if (effect == 0) continue;
      balance[c] = balance[c]! + effect;
      totals[c] = totals[c]! + _movement(op, effect);
      if (op.transferId == null && op.kind != OpKind.change) {
        final byCurrency = (effect > 0 ? income : expenses).putIfAbsent(
          op.categoryId,
          () => {},
        );
        byCurrency[c] = (byCurrency[c] ?? 0) + effect.abs();
      }
    }
    rows.add(
      ReportRow(
        op,
        balanceUsdCents: balance[Currency.usd]!,
        balanceCdfCents: balance[Currency.cdf]!,
      ),
    );
  }
  return BookReport(
    book: book,
    period: period,
    totals: totals,
    rows: rows,
    expenses: expenses,
    income: income,
    deletedCount: deletedCount,
    partial: partial,
  );
}

/// Additionne les totaux de plusieurs livres, devise par devise. Un transfert
/// entre deux de ces livres figure des deux côtés et s'annule à la clôture.
Map<Currency, CurrencyTotals> consolidate(Iterable<BookReport> reports) => {
  for (final c in Currency.values)
    c: reports.fold(const CurrencyTotals(), (sum, r) => sum + r.totals[c]!),
};

int _byDate(Operation a, Operation b) {
  final byDay = a.date.compareTo(b.date);
  if (byDay != 0) return byDay;
  final byEntry = a.createdAt.compareTo(b.createdAt);
  return byEntry != 0 ? byEntry : a.id.compareTo(b.id);
}

/// Range l'effet signé d'une opération : transfert d'abord, puis change, puis
/// entrée ou sortie.
CurrencyTotals _movement(Operation op, int effect) {
  final gain = effect > 0 ? effect : 0, loss = effect < 0 ? -effect : 0;
  if (op.transferId != null) {
    return CurrencyTotals(transferInCents: gain, transferOutCents: loss);
  }
  if (op.kind == OpKind.change) {
    return CurrencyTotals(changeInCents: gain, changeOutCents: loss);
  }
  return CurrencyTotals(incomeCents: gain, expenseCents: loss);
}
