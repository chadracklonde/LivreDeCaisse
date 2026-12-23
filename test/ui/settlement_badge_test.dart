import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:livre_de_caisse/app.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/payment.dart';
import 'package:livre_de_caisse/domain/settlement.dart';
import 'package:livre_de_caisse/ui/settlement_badge.dart';

import '../domain/doc_fixtures.dart';
import '../domain/payment_fixtures.dart';

String _plain(String s) => s.replaceAll(RegExp('[\u00a0\u202f]'), ' ');

/// Règlement d'une facture de 100,00 $.
Settlement _of(List<Payment> payments) => settlementOf(doc(), payments);

void main() {
  Future<List<String>> texts(
    WidgetTester tester,
    Widget badge, {
    double scale = 1,
  }) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(LivreDeCaisseApp(home: Scaffold(body: badge)));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    return [
      for (final t in tester.widgetList<Text>(find.byType(Text)))
        _plain(t.data!),
    ];
  }

  for (final (paid, label) in [
    (0, 'En attente'),
    (4000, 'Partiellement payée'),
    (10000, 'Payée'),
    (12000, 'Payée'),
  ]) {
    testWidgets('$paid centimes payés : « $label »', (tester) async {
      final s = _of([if (paid > 0) pay(amountCents: paid)]);
      expect(await texts(tester, SettlementBadge(s, docId: 'd1')), [label]);
      expect(find.byKey(const Key('settlement-badge-d1')), findsOneWidget);
    });
  }

  testWidgets('en retard : dit en plus de l\'état', (tester) async {
    final badge = SettlementBadge(_of(const []), docId: 'd1', overdue: true);
    expect(await texts(tester, badge, scale: 2), ['En attente', 'En retard']);
  });

  testWidgets('excédent à examiner, puis accepté', (tester) async {
    final toReview = _of([pay(amountCents: 20000)]);
    expect(
      await texts(
        tester,
        OverpaidBadge(toReview, Currency.usd, docId: 'd1'),
        scale: 2,
      ),
      ['Payé en trop de 100,00 \$ — à examiner'],
    );
    expect(find.byKey(const Key('overpaid-badge-d1')), findsOneWidget);

    final accepted = _of([pay(amountCents: 20000, excessAcceptedCents: 10000)]);
    expect(
      await texts(tester, OverpaidBadge(accepted, Currency.usd, docId: 'd1')),
      ['Trop-perçu (avoir) : 100,00 \$'],
    );
  });

  testWidgets('sans trop-perçu : rien', (tester) async {
    final s = _of([pay(amountCents: 10000)]);
    expect(
      await texts(tester, OverpaidBadge(s, Currency.usd, docId: 'd1')),
      isEmpty,
    );
  });
}
