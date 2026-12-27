import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/domain/budget.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/operation.dart';

import '../helpers/debt_screens.dart' show repayment;
import '../helpers/planning_screens.dart' show budget, spending;

void main() {
  test('identifiant : mois sur deux chiffres, catégorie, devise', () {
    expect(budget(categoryId: 'loyerLocaux').id, '2026-12-loyerLocaux-USD');
    expect(
      budget(month: 3, currency: Currency.cdf).id,
      '2026-03-fournitures-CDF',
    );
  });

  test('aller et retour du document ; clé inconnue ou absente refusée', () {
    final map = budget().toMap();
    final back = Budget.fromMap('b1', map);
    expect(back.bookId, 'b1');
    expect(back.id, budget().id);
    expect(back.toMap(), map);
    expect(
      () => Budget.fromMap('b1', {...map, 'autre': 1}),
      throwsArgumentError,
    );
    expect(
      () => Budget.fromMap('b1', {...map}..remove('year')),
      throwsArgumentError,
    );
  });

  test('consommé : sorties actives, ni transfert, ni change, ni entrée', () {
    final month = [
      spending('o1', 5000),
      spending('o2', 3000),
      spending('o3', 700, status: OpStatus.deleted),
      spending('o4', 800, transferId: 't1'),
      spending('o5', 900, kind: OpKind.change),
      spending('o6', 1000, kind: OpKind.entree),
      spending('o7', 1100, categoryId: 'autre'),
      spending('o8', 1200, currency: Currency.cdf),
    ];
    expect(spentCents(month, 'fournitures', Currency.usd), 8000);
    expect(spentCents(month, 'fournitures', Currency.cdf), 1200);
    expect(spentCents(month, 'loyerLocaux', Currency.usd), 0);
  });

  test('un paiement de facture annulé ne compte pas', () {
    expect(
      spentCents(
        [
          spending('o1', 5000, categoryId: 'ventesRecettes', paymentId: 'p1'),
          spending('o2', 300, categoryId: 'ventesRecettes'),
        ],
        'ventesRecettes',
        Currency.usd,
      ),
      300,
    );
  });

  test('un remboursement de dette versé compte', () {
    // Une sortie ordinaire : seul `debtPayments` la rattache à la dette.
    final paid = repayment('o1', 5000, kind: OpKind.sortie);
    expect(spentCents([paid], paid.categoryId, Currency.usd), 5000);
  });

  for (final (amount, spent, percent, level, left) in [
    (10000, 0, 0, BudgetLevel.ok, 10000),
    (10000, 7999, 79, BudgetLevel.ok, 2001),
    (10000, 8000, 80, BudgetLevel.near, 2000),
    (8000, 8000, 100, BudgetLevel.near, 0),
    (7900, 8000, 101, BudgetLevel.over, -100),
    // À peine dépassé : 100 % arrondi, mais dépassé.
    (100000, 100001, 100, BudgetLevel.over, -1),
  ]) {
    test('$spent sur $amount : $percent %, ${level.name}', () {
      final use = BudgetUse(budget(amountCents: amount), spent);
      expect(use.percent, percent);
      expect(use.level, level);
      expect(use.leftCents, left);
    });
  }

  test('dépassés d’abord, puis presque atteints ; ordre gardé ensuite', () {
    final uses = budgetUses(
      [
        budget(categoryId: 'loyerLocaux'),
        budget(categoryId: 'fournitures'),
        budget(categoryId: 'prestations'),
        budget(categoryId: 'autre', amountCents: 100),
        budget(categoryId: 'autre', currency: Currency.cdf),
      ],
      [spending('o1', 9000), spending('o2', 101, categoryId: 'autre')],
    );
    expect(
      [for (final u in uses) u.budget.id],
      [
        '2026-12-autre-USD',
        '2026-12-fournitures-USD',
        '2026-12-loyerLocaux-USD',
        '2026-12-prestations-USD',
        '2026-12-autre-CDF',
      ],
    );
    expect(uses.first.spentCents, 101);
    expect(uses.last.spentCents, 0);
  });
}
