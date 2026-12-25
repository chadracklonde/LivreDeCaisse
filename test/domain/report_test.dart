import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/domain/book.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/operation.dart';
import 'package:livre_de_caisse/domain/report.dart';

const usd = Currency.usd, cdf = Currency.cdf;

Book book({
  String id = 'b1',
  int openingUsd = 10500,
  int openingCdf = -2800000,
  int usdCents = 10000,
  int cdfCents = 0,
}) => Book(
  id: id,
  name: 'Livre $id',
  type: BookType.caisseBanque,
  color: 0xFF000000,
  archived: false,
  openingUsdCents: openingUsd,
  openingCdfCents: openingCdf,
  balanceUsdCents: usdCents,
  balanceCdfCents: cdfCents,
  createdAt: DateTime.utc(2026),
);

Operation op(
  String id,
  OpKind kind,
  int amount,
  DateTime date, {
  String bookId = 'b1',
  Currency currency = usd,
  String categoryId = 'divers',
  OpStatus status = OpStatus.active,
  DateTime? createdAt,
  String? transferId,
  String? paymentId,
  Currency? toCurrency,
  int? toAmount,
}) => Operation(
  id: id,
  bookId: bookId,
  kind: kind,
  title: 'T $id',
  currency: currency,
  amountCents: amount,
  rateX100: 280000,
  date: date,
  categoryId: categoryId,
  note: '',
  status: status,
  createdByUid: 'u1',
  createdByName: 'Awa',
  createdAt: createdAt ?? date.add(const Duration(hours: 8)),
  createdAsInterim: false,
  updatedAt: null,
  lastAuditId: null,
  hasAttachment: false,
  rev: 1,
  transferId: transferId,
  paymentId: paymentId,
  toCurrency: toCurrency,
  toAmountCents: toAmount,
);

/// Volontairement dans le désordre : le rapport trie lui-même.
final ops = [
  op('avril', OpKind.sortie, 3000, DateTime.utc(2026, 4, 2)),
  op(
    'transfert',
    OpKind.entree,
    500,
    DateTime.utc(2026, 3, 20),
    transferId: 't1',
  ),
  op(
    'change',
    OpKind.change,
    1000,
    DateTime.utc(2026, 3, 12),
    toCurrency: cdf,
    toAmount: 2800000,
  ),
  op(
    'supprimee',
    OpKind.entree,
    99900,
    DateTime.utc(2026, 3, 11),
    status: OpStatus.deleted,
  ),
  op(
    'sortie',
    OpKind.sortie,
    2000,
    DateTime.utc(2026, 3, 10),
    categoryId: 'fournitures',
  ),
  op(
    'entree',
    OpKind.entree,
    5000,
    DateTime.utc(2026, 3, 5),
    categoryId: 'ventesRecettes',
  ),
];

void main() {
  final mars = ReportPeriod.month(2026, 3);

  group('buildBookReport', () {
    test('mars : ouverture et clôture', () {
      final r = buildBookReport(book(), ops, mars);
      final u = r.totals[usd]!, c = r.totals[cdf]!;
      expect(u.openingCents, 10500);
      expect(u.incomeCents, 5000);
      expect(u.expenseCents, 2000);
      expect(u.changeOutCents, 1000);
      expect(u.changeInCents, 0);
      expect(u.transferInCents, 500);
      expect(u.transferOutCents, 0);
      expect(u.closingCents, 13000);
      expect(c.openingCents, -2800000);
      expect(c.changeInCents, 2800000);
      expect(c.incomeCents, 0);
      expect(c.closingCents, 0);
      expect(r.deletedCount, 1);
      expect(r.expenses, {
        'fournitures': {usd: 2000},
      });
      expect(r.income, {
        'ventesRecettes': {usd: 5000},
      });
      expect(r.partial, isFalse);
      expect(buildBookReport(book(), ops, mars, partial: true).partial, isTrue);
    });

    test('la dernière ligne vaut la clôture', () {
      final r = buildBookReport(book(), ops, mars);
      expect(r.rows.map((x) => x.op.id), [
        'entree',
        'sortie',
        'change',
        'transfert',
      ]);
      expect(r.rows.map((x) => x.balanceUsdCents), [
        15500,
        13500,
        12500,
        13000,
      ]);
      expect(r.rows.last.balanceUsdCents, r.totals[usd]!.closingCents);
      expect(r.rows.last.balanceCdfCents, r.totals[cdf]!.closingCents);
    });

    test('une période sans opération garde l\'ouverture', () {
      final r = buildBookReport(book(), [
        ops.first,
      ], ReportPeriod.day(DateTime.utc(2026, 4)));
      final u = r.totals[usd]!;
      expect(r.rows, isEmpty);
      expect(u.openingCents, 13000);
      expect(u.closingCents, u.openingCents);
      expect(r.deletedCount, 0);
    });

    test('période avant toute opération : ouverture du livre', () {
      final b = book();
      final r = buildBookReport(b, ops, ReportPeriod.month(2026, 1));
      expect(r.totals[usd]!.openingCents, b.openingUsdCents);
      expect(r.totals[cdf]!.openingCents, b.openingCdfCents);
      expect(r.rows, isEmpty);
    });

    test('une opération antérieure à la période est sans effet', () {
      final r = buildBookReport(book(), ops, ReportPeriod.month(2026, 4));
      expect(r.totals[usd]!.openingCents, 13000);
      expect(r.totals[usd]!.closingCents, 10000);
      expect(r.rows.single.op.id, 'avril');
      expect(r.deletedCount, 0);
    });

    test('une opération supprimée datée après la période est sans effet', () {
      final r = buildBookReport(book(), [
        ...ops,
        op(
          'supprimee-avril',
          OpKind.sortie,
          77700,
          DateTime.utc(2026, 4, 9),
          status: OpStatus.deleted,
        ),
      ], mars);
      expect(r.deletedCount, 1); // celle de mars seulement
      expect(r.rows, hasLength(4));
      expect(r.totals[usd]!.openingCents, 10500);
      expect(r.totals[usd]!.closingCents, 13000);
    });

    test('même jour : ordre de saisie, puis identifiant', () {
      final day = DateTime.utc(2026, 3, 5);
      final late = day.add(const Duration(hours: 9));
      final early = day.add(const Duration(hours: 7));
      final r = buildBookReport(book(), [
        op('c', OpKind.entree, 1, day, createdAt: late),
        op('b', OpKind.entree, 1, day, createdAt: late),
        op('z', OpKind.entree, 1, day, createdAt: early),
      ], mars);
      expect(r.rows.map((x) => x.op.id), ['z', 'b', 'c']);
    });

    test('un remboursement est une sortie, les catégories se cumulent', () {
      final day = DateTime.utc(2026, 3, 5);
      final r = buildBookReport(book(), [
        op('a', OpKind.sortie, 100, day, paymentId: 'p1'),
        op('b', OpKind.sortie, 200, day),
        op('c', OpKind.sortie, 700, day, currency: cdf),
      ], mars);
      expect(r.totals[usd]!.expenseCents, 300);
      expect(r.expenses, {
        'divers': {usd: 300, cdf: 700},
      });
    });
  });

  group('ReportPeriod', () {
    final jour = ReportPeriod.day(DateTime(2026, 12, 24, 23, 30));
    final decembre = ReportPeriod.month(2026, 12);
    final annee = ReportPeriod.year(2026);
    final libre = ReportPeriod.custom(
      DateTime.utc(2026, 3),
      DateTime.utc(2026, 3, 15),
    );

    test('bornes', () {
      expect(jour.from, DateTime.utc(2026, 12, 24));
      expect(jour.end, DateTime.utc(2026, 12, 25));
      expect(decembre.from, DateTime.utc(2026, 12));
      expect(decembre.end, DateTime.utc(2027));
      expect(annee.from, DateTime.utc(2026));
      expect(annee.end, DateTime.utc(2027));
      expect(libre.end, DateTime.utc(2026, 3, 16));
      expect(libre.contains(DateTime.utc(2026, 2, 28)), isFalse);
      expect(libre.contains(DateTime.utc(2026, 3)), isTrue);
      expect(libre.contains(DateTime.utc(2026, 3, 15)), isTrue);
      expect(libre.contains(DateTime.utc(2026, 3, 16)), isFalse);
    });

    test('libellés', () {
      expect(jour.label, '24 décembre 2026');
      expect(decembre.label, 'décembre 2026');
      expect(annee.label, 'année 2026');
      expect(libre.label, 'du 1 mars au 15 mars 2026');
      expect(
        ReportPeriod.custom(
          DateTime.utc(2025, 12, 15),
          DateTime.utc(2026, 1, 3),
        ).label,
        'du 15 décembre 2025 au 3 janvier 2026',
      );
    });

    test('noms de fichier', () {
      expect(jour.fileSlug, '2026-12-24');
      expect(decembre.fileSlug, '2026-12');
      expect(annee.fileSlug, '2026');
      expect(libre.fileSlug, '2026-03-01_2026-03-15');
    });

    test('une période à l\'envers est refusée', () {
      expect(
        () => ReportPeriod.custom(
          DateTime.utc(2026, 3, 15),
          DateTime.utc(2026, 3, 14),
        ),
        throwsArgumentError,
      );
    });
  });

  group('consolidate', () {
    test('deux livres et un transfert interne', () {
      final day = DateTime.utc(2026, 3, 8);
      final a = buildBookReport(book(usdCents: 9500), [
        op('o1', OpKind.sortie, 500, day, transferId: 't1'),
      ], mars);
      final b = buildBookReport(book(id: 'b2', usdCents: 2500), [
        op('o2', OpKind.entree, 500, day, bookId: 'b2', transferId: 't1'),
        op('o3', OpKind.entree, 300, day, bookId: 'b2'),
      ], mars);
      final all = consolidate([a, b]);
      final u = all[usd]!;
      expect(u.transferInCents, 500);
      expect(u.transferOutCents, 500);
      expect(u.incomeCents, 300);
      expect(u.openingCents, 11700);
      expect(u.closingCents, 12000);
      expect(
        u.closingCents,
        a.totals[usd]!.closingCents + b.totals[usd]!.closingCents,
      );
      expect(all[cdf]!.isEmpty, isTrue);
    });

    test('sans livre : les deux devises, vides', () {
      final all = consolidate([]);
      expect(all.keys, Currency.values);
      expect(all.values.every((t) => t.isEmpty), isTrue);
    });
  });

  test('isEmpty compte l\'ouverture', () {
    expect(const CurrencyTotals().isEmpty, isTrue);
    expect(const CurrencyTotals(openingCents: 1).isEmpty, isFalse);
    // Des mouvements qui s'annulent ne font pas une devise vide.
    expect(
      const CurrencyTotals(incomeCents: 5, expenseCents: 5).isEmpty,
      isFalse,
    );
  });
}
