import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/domain/document.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/payment.dart';
import 'package:livre_de_caisse/domain/settlement.dart';

import 'doc_fixtures.dart';
import 'payment_fixtures.dart';

void main() {
  test('reste, partiel, payé, payé en trop', () {
    final f = doc();
    expect(settlementOf(f, []).status, SettlementStatus.unpaid);
    final part = settlementOf(f, [pay(amountCents: 9999)]);
    expect((part.status, part.remainingCents), (SettlementStatus.partial, 1));
    expect(
      settlementOf(f, [pay(amountCents: 9999), pay(amountCents: 1)]).status,
      SettlementStatus.paid,
    );
    final over = settlementOf(f, [
      pay(amountCents: 10000),
      pay(amountCents: 10000),
    ]);
    expect(
      (over.status, over.remainingCents, over.overpaidCents),
      (SettlementStatus.paid, 0, 10000),
    );
  });

  test('exactement au total : ni reste ni excédent, un centime de plus si', () {
    final exact = settlementOf(doc(), [pay(amountCents: 10000)]);
    expect(
      (exact.status, exact.remainingCents, exact.overpaidCents),
      (SettlementStatus.paid, 0, 0),
    );
    expect(exact.excessToReview, isFalse);
    final over = settlementOf(doc(), [pay(amountCents: 10001)]);
    expect((over.remainingCents, over.overpaidCents), (0, 1));
    expect(over.excessToReview, isTrue);
  });

  test('excédent : à examiner, accepté, puis dépassé', () {
    final f = doc();
    final a = pay(id: 'a', amountCents: 10000);
    expect(
      settlementOf(f, [a, pay(id: 'b', amountCents: 2000)]).excessToReview,
      isTrue,
    );
    final ok = pay(id: 'b', amountCents: 2000, excessAcceptedCents: 2000);
    expect(settlementOf(f, [a, ok]).excessToReview, isFalse);
    expect(
      settlementOf(f, [a, ok, pay(id: 'c', amountCents: 1)]).excessToReview,
      isTrue,
    );
    // L'accord part avec le paiement qui le porte.
    final gone = pay(
      id: 'b',
      amountCents: 2000,
      excessAcceptedCents: 2000,
      cancelled: true,
    );
    expect(settlementOf(f, [a, gone]).acceptedExcessCents, 0);
  });

  group('accord et devise de la facture', () {
    // 5 000 FC acceptés sur un paiement imputé en francs.
    final fc = pay(
      id: 'fc',
      currency: Currency.cdf,
      creditCurrency: Currency.cdf,
      amountCents: 1000000,
      excessAcceptedCents: 500000,
    );

    test('un accord dans une autre devise ne cache pas l\'excédent', () {
      final s = settlementOf(doc(), [fc, pay(id: 'b', amountCents: 12000)]);
      expect((s.status, s.overpaidCents), (SettlementStatus.paid, 2000));
      expect((s.acceptedExcessCents, s.excessToReview), (0, true));
      expect((s.activeCount, s.mismatched), (2, true));
    });

    test('un accord dans la devise de la facture éteint l\'alerte', () {
      final ok = pay(id: 'b', amountCents: 12000, excessAcceptedCents: 2000);
      final s = settlementOf(doc(), [fc, ok]);
      expect((s.overpaidCents, s.acceptedExcessCents), (2000, 2000));
      expect(s.excessToReview, isFalse);
    });

    test('annuler le paiement qui porte l\'accord rallume l\'alerte', () {
      final a = pay(id: 'a', amountCents: 12000);
      Payment b({required bool cancelled}) => pay(
        id: 'b',
        amountCents: 500,
        excessAcceptedCents: 2500,
        cancelled: cancelled,
      );
      final before = settlementOf(doc(), [fc, a, b(cancelled: false)]);
      expect((before.overpaidCents, before.excessToReview), (2500, false));
      final after = settlementOf(doc(), [fc, a, b(cancelled: true)]);
      expect((after.overpaidCents, after.acceptedExcessCents), (2000, 0));
      expect(after.excessToReview, isTrue);
    });
  });

  test('le plus grand accord compte, quel que soit l\'ordre', () {
    final low = pay(id: 'a', amountCents: 10500, excessAcceptedCents: 500);
    final high = pay(id: 'b', amountCents: 200, excessAcceptedCents: 700);
    for (final list in [
      [low, high],
      [high, low],
    ]) {
      final s = settlementOf(doc(), list);
      expect((s.overpaidCents, s.acceptedExcessCents), (700, 700));
      expect(s.excessToReview, isFalse);
    }
  });

  test(
    'un paiement annulé ne compte pas',
    () => expect(
      settlementOf(doc(), [
        pay(amountCents: 10000, cancelled: true),
      ]).activeCount,
      0,
    ),
  );

  test('un paiement annulé ne laisse ni montant ni signalement', () {
    final s = settlementOf(doc(), [
      pay(amountCents: 10000, cancelled: true),
      pay(creditCurrency: Currency.cdf, cancelled: true),
    ]);
    expect(
      (s.status, s.creditedCents, s.mismatched),
      (SettlementStatus.unpaid, 0, false),
    );
  });

  test('autre devise de facture : non compté, signalé', () {
    final s = settlementOf(doc(), [
      pay(creditCurrency: Currency.cdf, currency: Currency.cdf),
    ]);
    expect((s.creditedCents, s.mismatched), (0, true));
    // Il reste un paiement actif : la devise de la facture est bloquée.
    expect((s.activeCount, s.status), (1, SettlementStatus.unpaid));
  });

  test('c\'est l\'imputation qui compte, pas le montant encaissé', () {
    final s = settlementOf(doc(), [
      pay(currency: Currency.cdf, amountCents: 14227500, creditCents: 4900),
    ]);
    expect(
      (s.creditedCents, s.remainingCents, s.mismatched),
      (4900, 5100, false),
    );
  });

  test('facture de total 0 : payée, jamais à encaisser ni en retard', () {
    final f = doc(discountCents: 10000);
    expect(f.totalCents, 0);
    final s = settlementOf(f, []);
    expect(s.status, SettlementStatus.paid);
    expect(isOverdue(f, s, day(2028, 1, 1)), isFalse);
    expect(receivablesOf([f], {}, day(2028, 1, 1)), isEmpty);
  });

  test('libellés de règlement', () {
    expect(
      [for (final s in SettlementStatus.values) s.labelFr],
      ['En attente', 'Partiellement payée', 'Payée'],
    );
  });

  test('solder dans l\'autre devise ne laisse aucun centime', () {
    // Facture de 100 000 FC réglée en dollars à 2 845,50.
    const rest = 10000000;
    final usd = suggestedAmountCents(
      rest,
      invoice: Currency.cdf,
      paid: Currency.usd,
      rateX100: 284550,
    );
    expect(usd, 3514);
    int credit(int a) => creditFor(
      a,
      paid: Currency.usd,
      invoice: Currency.cdf,
      rateX100: 284550,
      remainingCents: rest,
    );
    expect(credit(usd), rest); // et non 9 999 087
    expect(credit(3500), 9959250);
  });

  test('solder tout reste positif, dans les deux sens et à tout taux', () {
    for (final invoice in Currency.values) {
      for (final paid in Currency.values) {
        for (final rate in [1, 99, 100, 284550, 284551, maxRateX100]) {
          for (final rest in [
            for (var i = 1; i <= 300; i++) i,
            9999,
            10000,
            1234567,
            maxAmountCents,
          ]) {
            final amount = suggestedAmountCents(
              rest,
              invoice: invoice,
              paid: paid,
              rateX100: rate,
            );
            final why = '$rest ${invoice.code} en ${paid.code} à $rate';
            expect(amount, greaterThanOrEqualTo(1), reason: why);
            if (paid == invoice) expect(amount, rest, reason: why);
            expect(
              creditFor(
                amount,
                paid: paid,
                invoice: invoice,
                rateX100: rate,
                remainingCents: rest,
              ),
              rest,
              reason: why,
            );
          }
        }
      }
    }
  });

  test('un montant trop petit vaut 0 centime sur la facture', () {
    int credit(int cdf) => creditFor(
      cdf,
      paid: Currency.cdf,
      invoice: Currency.usd,
      rateX100: 284550,
      remainingCents: 10000,
    );
    expect((credit(1422), credit(1423)), (0, 1));
  });

  test('rien à payer : aucun montant proposé, conversion ordinaire', () {
    for (final paid in Currency.values) {
      expect(
        suggestedAmountCents(
          0,
          invoice: Currency.usd,
          paid: paid,
          rateX100: 284550,
        ),
        0,
      );
    }
    int credit(int cdf, int rest) => creditFor(
      cdf,
      paid: Currency.cdf,
      invoice: Currency.usd,
      rateX100: 284550,
      remainingCents: rest,
    );
    expect((credit(0, 0), credit(284550, 0)), (0, 100));
    // Un reste négatif n'est jamais « soldé ».
    expect(credit(0, -5), 0);
  });

  test('même devise : l\'imputation est le montant, même au-delà du reste', () {
    for (final c in Currency.values) {
      expect(
        creditFor(
          12345,
          paid: c,
          invoice: c,
          rateX100: 284550,
          remainingCents: 100,
        ),
        12345,
      );
    }
  });

  test('retard : échéance, sinon 30 jours ; le jour même n\'est pas en '
      'retard', () {
    final f = doc(dateMs: day(2026, 12, 1));
    expect(effectiveDueMs(f), day(2026, 12, 31));
    expect(isOverdue(f, settlementOf(f, []), day(2026, 12, 31)), isFalse);
    expect(isOverdue(f, settlementOf(f, []), day(2027, 1, 1)), isTrue);
    expect(
      isOverdue(f, settlementOf(f, [pay(amountCents: 10000)]), day(2027, 1, 1)),
      isFalse,
    );
  });

  test('retard : l\'échéance écrite prime ; ni annulée, ni devis', () {
    final f = doc(dateMs: day(2026, 12, 1), dueMs: day(2026, 12, 5));
    expect(effectiveDueMs(f), day(2026, 12, 5));
    final partial = settlementOf(f, [pay(amountCents: 9999)]);
    expect(isOverdue(f, partial, day(2026, 12, 5)), isFalse);
    expect(isOverdue(f, partial, day(2026, 12, 6)), isTrue);
    for (final d in [
      f.copyWith(status: DocStatus.cancelled),
      doc(type: DocType.proforma, dateMs: day(2026, 1, 1)),
    ]) {
      expect(isOverdue(d, settlementOf(d, []), day(2027, 6, 1)), isFalse);
    }
  });

  group('totaux et « À encaisser »', () {
    final today = day(2027, 1, 10);
    final docs = [
      // Échéance par défaut : 04/01/2027.
      doc(id: 'half', dateMs: day(2026, 12, 5)),
      doc(id: 'unpaid', dateMs: day(2027, 1, 2), dueMs: day(2027, 1, 10)),
      doc(id: 'over', dateMs: day(2027, 1, 3)),
      doc(
        id: 'fc',
        currency: Currency.cdf,
        lines: [line(100, 10000000)],
        dateMs: day(2026, 11, 1),
      ),
      doc(id: 'gone', status: DocStatus.cancelled, dateMs: day(2027, 1, 4)),
      doc(id: 'pf', type: DocType.proforma, dateMs: day(2027, 1, 4)),
      doc(
        id: 'q',
        type: DocType.quote,
        dateMs: day(2027, 1, 4),
        sections: [
          QuoteSection(name: 'A', items: [line(100, 7777)]),
        ],
      ),
    ];
    final byDoc = <String, List<Payment>>{
      'half': [pay(docId: 'half')],
      'over': [
        pay(docId: 'over', amountCents: 10000),
        pay(id: 'p2', docId: 'over', amountCents: 2500),
      ],
      'fc': [
        // 10,00 $ à 2 845,50 : 28 455,00 FC.
        pay(docId: 'fc', amountCents: 1000, creditCurrency: Currency.cdf),
      ],
      'gone': [pay(docId: 'gone')],
    };

    test('par devise, au centime', () {
      final totals = computeInvoiceTotals(docs, byDoc, today);
      expect(totals.keys.toSet(), Currency.values.toSet());
      final usd = totals[Currency.usd]!, cdf = totals[Currency.cdf]!;
      expect(
        (usd.collectedCents, usd.toCollectCents, usd.overpaidCents),
        (17500, 15000, 2500),
      );
      expect(
        (cdf.collectedCents, cdf.toCollectCents, cdf.overpaidCents),
        (2845500, 7154500, 0),
      );
      // Factures datées de janvier 2027 : « unpaid » et « over ».
      expect((usd.monthTurnoverCents, cdf.monthTurnoverCents), (20000, 0));

      final due = receivablesOf(docs, byDoc, today);
      for (final (c, total) in [
        (Currency.usd, 30000),
        (Currency.cdf, 10000000),
      ]) {
        final t = totals[c]!;
        expect(
          t.toCollectCents,
          due
              .where((r) => r.invoice.currency == c)
              .fold(0, (sum, r) => sum + r.settlement.remainingCents),
        );
        expect(t.collectedCents + t.toCollectCents, total + t.overpaidCents);
      }
    });

    test('de la plus ancienne échéance à la plus récente', () {
      final due = receivablesOf(docs, byDoc, today);
      expect([for (final r in due) r.invoice.id], ['fc', 'half', 'unpaid']);
      expect(
        [for (final r in due) r.dueMs],
        [day(2026, 12, 1), day(2027, 1, 4), day(2027, 1, 10)],
      );
      expect([for (final r in due) r.daysLate], [40, 6, 0]);
      expect([for (final r in due) r.overdue], [true, true, false]);
      for (final r in due) {
        expect(r.overdue, isOverdue(r.invoice, r.settlement, today));
      }
    });

    test('à échéance égale, la plus ancienne facture d\'abord', () {
      final a = doc(id: 'a', dateMs: day(2027, 1, 2), dueMs: today);
      final b = doc(id: 'b', dateMs: day(2027, 1, 1), dueMs: today);
      final c = doc(id: 'c', dateMs: day(2027, 1, 1), dueMs: today);
      for (final list in [
        [a, b, c],
        [c, b, a],
      ]) {
        expect(
          [for (final r in receivablesOf(list, {}, today)) r.invoice.id],
          ['b', 'c', 'a'],
        );
      }
    });

    test('échéance à venir : aucun jour de retard', () {
      final f = doc(dateMs: day(2027, 1, 9));
      final r = receivablesOf([f], {}, today).single;
      expect((r.daysLate, r.overdue), (0, false));
    });

    test('le mois du chiffre d\'affaires tient compte de l\'année', () {
      final f = doc(dateMs: day(2026, 1, 31));
      int turnover(int todayMs) => computeInvoiceTotals(
        [f],
        {},
        todayMs,
      )[Currency.usd]!.monthTurnoverCents;
      expect(turnover(day(2026, 1, 1)), 10000);
      expect(turnover(day(2026, 2, 1)), 0);
      expect(turnover(day(2027, 1, 31)), 0);
    });

    test('aucune facture : aucun total', () {
      expect(computeInvoiceTotals([], {}, today), isEmpty);
    });
  });

  group('rateGapOf : écart entre les montants et le taux du paiement', () {
    // Taux : 1 $ = 2 845,50 FC.
    Payment francs(int amount, int credit, {bool cancelled = false}) => pay(
      currency: Currency.cdf,
      amountCents: amount,
      creditCents: credit,
      cancelled: cancelled,
    );
    Payment dollars(int amount, int credit) => pay(
      amountCents: amount,
      creditCurrency: Currency.cdf,
      creditCents: credit,
    );

    test('1 000 FC reçus, 1 000 \$ retirés de la facture', () {
      final gap = rateGapOf(francs(100000, 100000))!;
      expect((gap.effectiveX100, gap.rateX100), (100, 284550));
      expect(gap.tenthsOfPercent, 999, reason: 'jamais arrondi à 100 %');
    });

    test('plus de 5 % seulement, dans les deux sens et les deux devises', () {
      // 100,00 $ au taux du jour : 284 550 FC.
      expect(rateGapOf(francs(28455000, 10000)), isNull);
      expect(rateGapOf(francs(27032250, 10000)), isNull, reason: '-5 %');
      expect(rateGapOf(francs(27032000, 10000)), isNotNull);
      expect(rateGapOf(francs(29877700, 10000)), isNull, reason: '+5 %');
      expect(rateGapOf(francs(29878000, 10000))!.tenthsOfPercent, 50);
      expect(rateGapOf(dollars(10000, 28455000)), isNull);
      expect(rateGapOf(dollars(10000, 27032000)), isNotNull);
      expect(rateGapOf(dollars(10000, 56910000))!.tenthsOfPercent, 1000);
    });

    test('un écart d\'arrondi sur un petit montant ne compte pas', () {
      // 40 FC font 1,4 centime de dollar, arrondi à 1 : 40 % d'écart apparent.
      expect(rateGapOf(francs(4000, 1)), isNull);
      expect(rateGapOf(francs(4000, 3)), isNotNull);
      // 100 FC restants, soldés par 4 centimes : 13 % d'écart apparent.
      expect(rateGapOf(dollars(4, 10000)), isNull);
      // Un reste d'un centime de franc se solde par un centime de dollar.
      expect(rateGapOf(dollars(1, 1)), isNull);
    });

    test('rien sans conversion ; un paiement annulé ne compte plus', () {
      expect(rateGapOf(pay()), isNull);
      expect(rateGapOf(francs(100000, 100000, cancelled: true)), isNull);
    });
  });
}
