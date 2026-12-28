import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/domain/debt.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/operation.dart';

import 'doc_fixtures.dart' show day;

/// Dette de 100,00 $ à encaisser, échue le 20/12/2026.
Debt debt({
  String id = 'd1',
  DebtSide side = DebtSide.receivable,
  Currency currency = Currency.usd,
  int amountCents = 10000,
  int? dateMs,
  int? dueMs,
  bool noDue = false,
  DebtStatus status = DebtStatus.open,
}) => Debt(
  id: id,
  bookId: 'b1',
  side: side,
  party: 'Jean Fictif',
  clientId: 'c1',
  phone: '+243000000000',
  description: 'Avance',
  currency: currency,
  amountCents: amountCents,
  dateMs: dateMs ?? day(2026, 12, 1),
  dueMs: noDue ? null : dueMs ?? day(2026, 12, 20),
  status: status,
  createdByUid: 'u1',
  createdByName: 'Awa',
  createdAt: 1700000000000,
  lastAuditId: 'a1',
  rev: 2,
);

Operation op(
  int amountCents, {
  OpKind kind = OpKind.entree,
  Currency currency = Currency.usd,
  OpStatus status = OpStatus.active,
}) => Operation(
  id: 'o$amountCents',
  bookId: 'b1',
  kind: kind,
  title: 'Remboursement',
  currency: currency,
  amountCents: amountCents,
  rateX100: 284550,
  date: DateTime.utc(2026, 12, 21),
  categoryId: 'autre',
  note: '',
  status: status,
  createdByUid: 'u1',
  createdByName: 'Awa',
  createdAt: DateTime.utc(2026, 12, 21, 8),
  createdAsInterim: false,
  updatedAt: null,
  lastAuditId: null,
  hasAttachment: false,
  rev: 1,
  transferId: null,
  toCurrency: null,
  toAmountCents: null,
);

void main() {
  DebtState state(List<Operation> linked, {Debt? d, bool complete = true}) =>
      debtStateOf(d ?? debt(), linked, complete: complete);

  group('debtStateOf', () {
    test('sans remboursement : tout reste dû', () {
      final s = state([]);
      expect((s.paidCents, s.dueCents, s.excessCents), (0, 10000, 0));
      expect((s.settled, s.complete), (false, true));
      expect(s.payments, isEmpty);
    });

    test('remboursements partiels', () {
      final s = state([op(3000), op(2000)]);
      expect((s.paidCents, s.dueCents, s.excessCents), (5000, 5000, 0));
      expect(s.settled, isFalse);
      expect([for (final p in s.payments) p.amountCents], [3000, 2000]);
    });

    test('une opération supprimée ne compte pas', () {
      final s = state([op(3000), op(2000, status: OpStatus.deleted)]);
      expect((s.paidCents, s.dueCents), (3000, 7000));
      expect(s.payments, hasLength(1));
    });

    test('une opération passée en CDF est signalée, jamais additionnée', () {
      final s = state([
        op(3000),
        op(2000, currency: Currency.cdf),
        op(9, currency: Currency.cdf, status: OpStatus.deleted),
      ]);
      expect((s.paidCents, s.otherCurrency, s.wrongSide), (3000, 1, 0));
      expect(s.payments, hasLength(1));
    });

    test('une opération passée dans l\'autre sens ne rembourse rien', () {
      final s = state([op(3000), op(2000, kind: OpKind.sortie)]);
      expect((s.paidCents, s.otherCurrency, s.wrongSide), (3000, 0, 1));
      final owed = state([
        op(3000),
        op(2000, kind: OpKind.sortie),
      ], d: debt(side: DebtSide.payable));
      expect((owed.paidCents, owed.wrongSide), (2000, 1));
    });

    test('exactement remboursée, puis en trop : jamais de reste négatif', () {
      final exact = state([op(10000)]);
      expect((exact.dueCents, exact.excessCents), (0, 0));
      expect(exact.settled, isTrue);
      final over = state([op(12000)]);
      expect((over.dueCents, over.excessCents), (0, 2000));
      expect(over.settled, isTrue);
    });

    test('incomplet : jamais réglée, même à 100 %', () {
      final s = state([op(10000)], complete: false);
      expect((s.paidCents, s.settled, s.complete), (10000, false, false));
    });
  });

  group('isDebtOverdue', () {
    final today = day(2026, 12, 20);

    test('en retard le lendemain de l\'échéance, pas le jour même', () {
      expect(isDebtOverdue(debt(), state([]), today), isFalse);
      expect(isDebtOverdue(debt(), state([]), day(2026, 12, 21)), isTrue);
    });

    test('jamais sans échéance, classée, annulée, réglée ou incomplète', () {
      final late = day(2027, 6, 1);
      bool overdue(Debt d, DebtState s) => isDebtOverdue(d, s, late);
      expect(overdue(debt(noDue: true), state([])), isFalse);
      expect(overdue(debt(status: DebtStatus.closed), state([])), isFalse);
      expect(overdue(debt(status: DebtStatus.cancelled), state([])), isFalse);
      expect(overdue(debt(), state([op(10000)])), isFalse);
      expect(overdue(debt(), state([], complete: false)), isFalse);
      expect(overdue(debt(), state([op(9999)])), isTrue);
    });

    test('jamais tant qu\'un remboursement est à examiner', () {
      final late = day(2027, 6, 1);
      DebtState aside({int currency = 0, int side = 0}) => DebtState(
        paidCents: 0,
        dueCents: 10000,
        excessCents: 0,
        settled: false,
        complete: true,
        payments: const [],
        otherCurrency: currency,
        wrongSide: side,
      );
      expect(isDebtOverdue(debt(), aside(), late), isTrue);
      expect(isDebtOverdue(debt(), aside(currency: 1), late), isFalse);
      expect(isDebtOverdue(debt(), aside(side: 1), late), isFalse);
    });
  });

  test('compareDebts : échéance proche, sans échéance en dernier', () {
    final debts = [
      debt(id: 'sans-2', noDue: true, dateMs: day(2026, 12, 2)),
      debt(id: 'loin', dueMs: day(2027, 3, 1)),
      debt(id: 'sans-1', noDue: true),
      debt(id: 'b'),
      debt(id: 'a'),
    ]..sort(compareDebts);
    expect(
      [for (final d in debts) d.id],
      ['a', 'b', 'loin', 'sans-1', 'sans-2'],
    );
  });

  test('sens du remboursement et libellés', () {
    expect(DebtSide.receivable.paymentKind, OpKind.entree);
    expect(DebtSide.payable.paymentKind, OpKind.sortie);
    expect(
      [for (final s in DebtSide.values) s.labelFr],
      ['À encaisser', 'À payer'],
    );
  });

  group('documents', () {
    test('Debt : aller-retour, sans id ni livre', () {
      for (final d in [debt(), debt(noDue: true, side: DebtSide.payable)]) {
        final map = d.toMap();
        expect(map.keys, isNot(contains('id')));
        expect(map.keys, isNot(contains('bookId')));
        final back = Debt.fromMap('b1', 'd1', map);
        expect((back.id, back.bookId), ('d1', 'b1'));
        expect(back.toMap(), map);
      }
      expect(debt().toMap(), containsPair('side', 'receivable'));
    });

    test('DebtPayment : aller-retour, sans id', () {
      const p = DebtPayment(
        opId: 'o1',
        debtId: 'd1',
        createdByUid: 'u1',
        createdAt: 5,
      );
      expect(p.toMap(), {'debtId': 'd1', 'createdByUid': 'u1', 'createdAt': 5});
      final back = DebtPayment.fromMap('o1', p.toMap());
      expect(back.opId, 'o1');
      expect(back.toMap(), p.toMap());
    });

    test('clé inconnue, manquante ou de mauvais type : erreur', () {
      const payment = {'debtId': 'd1', 'createdByUid': 'u1', 'createdAt': 5};
      for (final (map, read) in <(Map<String, Object?>, Function)>[
        (debt().toMap(), (Map<String, Object?> m) => Debt.fromMap('b', 'd', m)),
        (payment, (Map<String, Object?> m) => DebtPayment.fromMap('o', m)),
      ]) {
        expect(() => read({...map, 'autre': 1}), throwsArgumentError);
        for (final key in map.keys) {
          expect(
            () => read({...map}..remove(key)),
            throwsArgumentError,
            reason: key,
          );
          expect(
            () => read({...map, key: 1.5}),
            throwsArgumentError,
            reason: key,
          );
        }
      }
      expect(
        () => Debt.fromMap('b', 'd', {...debt().toMap(), 'side': 'in'}),
        throwsArgumentError,
      );
    });
  });
}
