import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/domain/book.dart';
import 'package:livre_de_caisse/domain/goal.dart';
import 'package:livre_de_caisse/domain/money.dart';

import '../helpers/planning_screens.dart' show goal, goalMove;

Book _book({int usd = 0, int cdf = 0}) => Book(
  id: 'b1',
  name: 'Caisse',
  type: BookType.caisseEspeces,
  color: 1,
  archived: false,
  openingUsdCents: 0,
  openingCdfCents: 0,
  balanceUsdCents: usd,
  balanceCdfCents: cdf,
  createdAt: DateTime.utc(2026),
);

void main() {
  GoalState state(List<int> amounts, {bool complete = true, Goal? of}) =>
      goalStateOf(of ?? goal(), [
        for (final (i, a) in amounts.indexed) goalMove('m$i', a),
      ], complete: complete);

  group('goalStateOf', () {
    test('apports moins retraits : 250 sur 500, 50 %', () {
      final s = state([20000, 10000, -5000]);
      expect(s.savedCents, 25000);
      expect(s.leftCents, 25000);
      expect(s.percent, 50);
      expect(s.reached, isFalse);
      expect(s.complete, isTrue);
    });

    test('à la cible, puis au-delà : atteinte, pourcentage réel', () {
      expect(state([50000]).reached, isTrue);
      expect(state([49999]).reached, isFalse);
      expect(state([49999]).percent, 99);
      final s = state([60000]);
      expect(s.reached, isTrue);
      expect(s.percent, 120);
      expect(s.leftCents, 0);
    });

    test('incomplet : jamais atteinte', () {
      final s = state([60000], complete: false);
      expect(s.reached, isFalse);
      expect(s.complete, isFalse);
      expect(s.savedCents, 60000);
    });

    test('les mouvements d’un autre objectif ne comptent pas', () {
      final s = goalStateOf(goal(), [
        goalMove('m1', 100),
        goalMove('m2', 900, goalId: 'autre'),
      ], complete: true);
      expect(s.savedCents, 100);
    });
  });

  group('availableCents', () {
    ({Goal goal, GoalState state}) held(int cents, {Goal? of}) =>
        (goal: of ?? goal(), state: state([cents], of: of));

    test('plus que le solde : négatif', () {
      expect(
        availableCents(_book(usd: 10000), Currency.usd, [held(15000)]),
        -5000,
      );
    });

    test('un objectif archivé ne réserve rien', () {
      final archived = goal(id: 'g2', archived: true);
      expect(
        availableCents(_book(usd: 10000), Currency.usd, [
          held(3000),
          (
            goal: archived,
            state: goalStateOf(archived, [
              goalMove('m', 5000, goalId: 'g2'),
            ], complete: true),
          ),
        ]),
        7000,
      );
    });

    test('devises séparées', () {
      final book = _book(usd: 10000, cdf: 700);
      expect(availableCents(book, Currency.usd, [held(3000)]), 7000);
      expect(availableCents(book, Currency.cdf, [held(3000)]), 700);
    });

    test('trop retiré : le disponible ne dépasse pas le solde', () {
      expect(
        availableCents(_book(usd: 10000), Currency.usd, [held(-500)]),
        10000,
      );
    });
  });

  group('documents', () {
    test('aller et retour, échéance comprise', () {
      for (final g in [
        goal(),
        goal(dueMs: DateTime.utc(2027, 3, 1).millisecondsSinceEpoch),
      ]) {
        final back = Goal.fromMap('b1', 'g1', g.toMap());
        expect(back.toMap(), g.toMap());
        expect((back.bookId, back.id), ('b1', 'g1'));
      }
      final m = goalMove('m1', -5);
      expect(GoalMove.fromMap('m1', m.toMap()).toMap(), m.toMap());
    });

    test('clé manquante ou inconnue, type faux : refusés', () {
      for (final map in [
        {...goal().toMap(), 'autre': 1},
        {...goal().toMap()}..remove('dueMs'),
        {...goal().toMap(), 'targetCents': '5'},
        {...goal().toMap(), 'targetCents': 0},
        {...goal().toMap(), 'currency': 'EUR'},
      ]) {
        expect(() => Goal.fromMap('b1', 'g1', map), throwsArgumentError);
      }
      expect(
        () => GoalMove.fromMap('m', {...goalMove('m', 1).toMap(), 'x': 1}),
        throwsArgumentError,
      );
    });
  });

  test('ordre : en cours par échéance puis nom, archivés à la fin', () {
    final list = [
      goal(id: 'arch', name: 'A', archived: true),
      goal(id: 'z', name: 'Zoé'),
      goal(id: 'a', name: 'abri'),
      goal(id: 'late', name: 'X', dueMs: 200),
      goal(id: 'soon', name: 'Y', dueMs: 100),
    ]..sort(compareGoals);
    expect([for (final g in list) g.id], ['soon', 'late', 'a', 'z', 'arch']);
  });
}
