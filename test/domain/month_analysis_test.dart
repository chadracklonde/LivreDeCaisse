import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/month_analysis.dart';
import 'package:livre_de_caisse/domain/operation.dart';
import 'package:livre_de_caisse/domain/report.dart';

import 'report_test.dart' show book, op, usd, cdf;

void main() {
  final today = DateTime.utc(2027, 2, 14);

  BookReport report(List<Operation> ops, {int year = 2027, int month = 2}) =>
      buildBookReport(book(), ops, analysisPeriod(year, month, today));

  Operation out(
    String id,
    int cents,
    DateTime date, {
    String categoryId = 'fournitures',
    Currency currency = usd,
    String? transferId,
    String? paymentId,
    OpStatus status = OpStatus.active,
  }) => op(
    id,
    OpKind.sortie,
    cents,
    date,
    categoryId: categoryId,
    currency: currency,
    transferId: transferId,
    paymentId: paymentId,
    status: status,
  );

  group('période lue', () {
    test('six mois, à cheval sur deux années', () {
      final p = analysisPeriod(2027, 2, today);
      expect(p.from, DateTime.utc(2026, 9));
      expect(p.end, DateTime.utc(2027, 3));
    });

    test('mois passé : jusqu’à aujourd’hui, pour voir les annulations', () {
      final p = analysisPeriod(2026, 10, today);
      expect(p.from, DateTime.utc(2026, 5));
      expect(p.end, DateTime.utc(2027, 2, 15));
    });
  });

  group('monthPoints', () {
    test('six points dans l’ordre, mois vides à zéro', () {
      final points = monthPoints(
        report([
          op('e1', OpKind.entree, 5000, DateTime.utc(2026, 9, 1)),
          out('s1', 700, DateTime.utc(2026, 9, 30)),
          out('s2', 300, DateTime.utc(2026, 12, 31)),
          op('e2', OpKind.entree, 900, DateTime.utc(2027, 1, 1)),
          out('s3', 40, DateTime.utc(2027, 2, 28)),
          out('fc', 99999, DateTime.utc(2027, 2, 3), currency: cdf),
        ]),
        usd,
      );
      expect(
        [
          for (final p in points)
            (p.year, p.month, p.incomeCents, p.expenseCents),
        ],
        [
          (2026, 9, 5000, 700),
          (2026, 10, 0, 0),
          (2026, 11, 0, 0),
          (2026, 12, 0, 300),
          (2027, 1, 900, 0),
          (2027, 2, 0, 40),
        ],
      );
    });

    test('aucune opération : six zéros', () {
      final points = monthPoints(report([]), usd);
      expect(points, hasLength(6));
      expect(points.every((p) => p.incomeCents + p.expenseCents == 0), isTrue);
    });

    test('ni transfert, ni change, ni opération supprimée', () {
      final day = DateTime.utc(2027, 2, 3);
      final points = monthPoints(
        report([
          out('t', 100, day, transferId: 't1'),
          op('t2', OpKind.entree, 100, day, transferId: 't2'),
          op('c', OpKind.change, 100, day, toCurrency: cdf, toAmount: 280000),
          out('d', 100, day, status: OpStatus.deleted),
        ]),
        usd,
      );
      expect(points.last.incomeCents, 0);
      expect(points.last.expenseCents, 0);
    });

    test('paiement annulé : ni entrée ni sortie, même un autre mois', () {
      final ops = [
        op(
          'p',
          OpKind.entree,
          8000,
          DateTime.utc(2026, 10, 5),
          paymentId: 'p1',
        ),
        op('q', OpKind.entree, 500, DateTime.utc(2026, 10, 6), paymentId: 'p2'),
        out('x', 8000, DateTime.utc(2027, 1, 5), paymentId: 'p1'),
        // Le paiement annulé est d'avant les six mois.
        out('y', 60, DateTime.utc(2027, 1, 6), paymentId: 'p0'),
      ];
      final points = monthPoints(report(ops), usd);
      expect([for (final p in points) p.incomeCents], [0, 500, 0, 0, 0, 0]);
      expect([for (final p in points) p.expenseCents], everyElement(0));
      // Annulé après le mois choisi : octobre garde le même chiffre.
      final before = monthPoints(report(ops, year: 2026, month: 10), usd);
      expect(before, hasLength(6));
      expect((before.last.month, before.last.incomeCents), (10, 500));
    });
  });

  group('expenseShares', () {
    final day = DateTime.utc(2027, 2, 3);
    List<(String, int, int)> shares(List<Operation> ops, [Currency c = usd]) =>
        [
          for (final s in expenseShares(report(ops), 2027, 2, c))
            (s.categoryId, s.cents, s.percent),
        ];

    test('décroissant ; le reste va à la plus grande ; somme de 100', () {
      expect(
        shares([
          out('a', 100, day, categoryId: 'loyerLocaux'),
          out('b', 60, day),
          out('b2', 41, day),
          out('c', 100, day, categoryId: 'autre'),
          out('m', 5000, DateTime.utc(2027, 1, 31)),
          out('f', 5000, day, currency: cdf),
        ]),
        [
          ('fournitures', 101, 34),
          ('loyerLocaux', 100, 33),
          ('autre', 100, 33),
        ],
      );
    });

    test('cinq catégories, puis « Autres », à la fin même si elle domine', () {
      const ids = [
        'loyerLocaux',
        'stockAchats',
        'transportLogistique',
        'restaurationMission',
        'santeSocial',
        'equipementDivers',
        'fournitures',
        'facturesTaxes',
      ];
      final got = shares([
        for (final (i, id) in ids.indexed)
          out('o$i', 100 - i, day, categoryId: id),
      ]);
      expect([for (final s in got) s.$1], [...ids.take(5), otherShares]);
      expect(got.last.$2, 95 + 94 + 93);
      expect(got.fold(0, (n, s) => n + s.$3), 100);
      // 282 sur 772 : la plus grande part reçoit le reste.
      expect(got.last.$3, greaterThan(282 * 100 ~/ 772));
    });

    test('remboursement de dette compté, paiement annulé et transfert non', () {
      expect(
        shares([
          out('a', 100, day),
          out('p', 900, day, paymentId: 'p1', categoryId: 'ventesRecettes'),
          out('t', 900, day, transferId: 't1', categoryId: 'autre'),
          op('e', OpKind.entree, 900, day, categoryId: 'autre'),
        ]),
        [('fournitures', 100, 100)],
      );
    });

    test('catégorie d’une version future : rangée dans « Autre »', () {
      expect(
        shares([
          out('a', 60, day, categoryId: 'autre'),
          out('b', 40, day, categoryId: 'inconnue'),
        ]),
        [('autre', 100, 100)],
      );
    });

    test('aucune dépense : liste vide', () => expect(shares([]), isEmpty));
  });
}
