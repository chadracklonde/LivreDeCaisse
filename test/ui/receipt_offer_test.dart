import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:livre_de_caisse/data/outbox.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/payment.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/ui/receipt_offer.dart';

import '../domain/doc_fixtures.dart';
import '../domain/payment_fixtures.dart';
import '../domain/receipt_fixtures.dart';
import '../helpers/gated_firestore.dart';
import '../helpers/receipt_screens.dart';
import '../helpers/whole_text.dart';

const _next = '0152/DR-RTC-MALI/2026';

void main() {
  late GatedFirestore db;
  late ReceiptRepos repos;
  late Payment payment;

  setUp(() async {
    db = GatedFirestore();
    SharedPreferences.setMockInitialValues({});
    repos = ReceiptRepos(
      db,
      outbox: Outbox(await SharedPreferences.getInstance()),
    );
    payment = pay(payer: 'Mme Y', amountCents: 8000);
    await db.doc('$root/payments/p1').set(payment.toMap());
  });

  /// Un reçu 0151 existe : le suivant est 0152.
  Future<void> series() => db
      .doc('$root/receipts/x-1')
      .set(receipt(id: 'x-1', sourceId: 'x').toMap());

  Future<void> open(WidgetTester tester, {Member? me, double scale = 1}) =>
      pumpOpener(
        tester,
        (context) => showReceiptOffer(
          context,
          payment: payment,
          invoice: doc(lines: [line(100, 18000)]),
          book: book('b1', 'Caisse'),
          me: me ?? member(Role.caissier),
          workspaceId: ws,
          receipts: repos.receipts,
          now: () => receiptNow,
        ),
        scale: scale,
      );

  Future<Map<String, dynamic>?> stored() async =>
      (await db.doc('$root/receipts/p1-1').get()).data();

  testWidgets('un geste émet le reçu proposé', (tester) async {
    await series();
    await open(tester);
    expect(find.text('Paiement enregistré'), findsOneWidget);
    expect(typed(tester, 'receipt-offer-number'), _next);
    await tapKey(tester, 'receipt-offer-issue');
    final r = (await stored())!;
    expect((r['number'], r['payer'], r['amountCents']), (_next, 'Mme Y', 8000));
    expect(find.text('Paiement enregistré'), findsNothing);
    expect(find.text('Reçu n° $_next émis.'), findsOneWidget);
  });

  testWidgets('le numéro se corrige sur place', (tester) async {
    await series();
    await open(tester);
    await tester.enterText(
      k('receipt-offer-number'),
      ' 0200/DR-RTC-MALI/2025 ',
    );
    await tester.pump();
    expect(k('receipt-year-hint'), findsOneWidget);
    await tapKey(tester, 'receipt-offer-issue');
    expect((await stored())!['number'], '0200/DR-RTC-MALI/2025');
  });

  testWidgets('double appui : un seul lot, et rien d\'annoncé avant', (
    tester,
  ) async {
    await series();
    await open(tester);
    db.gate = Completer<void>();
    await tester.tap(k('receipt-offer-issue'));
    await tester.tap(k('receipt-offer-issue'));
    await tester.pump();
    expect(k('receipt-busy'), findsOneWidget);
    expect(enabled(tester, 'receipt-offer-later'), isFalse);
    expect(saying('émis'), findsNothing);
    await settle(tester);
    // Hors ligne, la feuille se ferme dès la mise en file.
    expect(find.text('Paiement enregistré'), findsNothing);
    expect(repos.outbox!.pending, hasLength(1));
    await tester.pump(const Duration(seconds: 2));
    expect(saying('en attente d\'envoi'), findsOneWidget);
    db.gate!.complete();
    await settle(tester);
    expect((await db.collection('$root/receipts').get()).size, 2);
    expect(repos.outbox!.pending, isEmpty);
  });

  testWidgets('« Plus tard » n\'écrit rien', (tester) async {
    await series();
    await open(tester);
    await tapKey(tester, 'receipt-offer-later');
    expect(find.text('Paiement enregistré'), findsNothing);
    expect(await stored(), isNull);
  });

  testWidgets('« Modifier avant » ouvre le formulaire, numéro compris', (
    tester,
  ) async {
    await series();
    await open(tester);
    await tester.enterText(k('receipt-offer-number'), '0300/DR-RTC-MALI/2026');
    await tapKey(tester, 'receipt-offer-edit');
    expect(typed(tester, 'receipt-number'), '0300/DR-RTC-MALI/2026');
    expect(typed(tester, 'receipt-payer'), 'Mme Y');
    await tester.enterText(k('receipt-payer'), 'M. Z');
    await tapKey(tester, 'receipt-submit');
    expect((await stored())!['payer'], 'M. Z');
  });

  testWidgets('sans série : le premier bouton demande le numéro', (
    tester,
  ) async {
    await open(tester);
    expect(k('receipt-offer-number'), findsNothing);
    await tapKey(tester, 'receipt-offer-issue');
    expect(await stored(), isNull);
    expect(typed(tester, 'receipt-number'), '');
    await tester.enterText(k('receipt-number'), '0150/DR-RTC-MALI/2026');
    await tapKey(tester, 'receipt-submit');
    expect((await stored())!['number'], '0150/DR-RTC-MALI/2026');
  });

  testWidgets('numéro déjà pris : dit sur place', (tester) async {
    await db
        .doc('$root/receipts/x-1')
        .set(
          receipt(
            id: 'x-1',
            sourceId: 'x',
            number: '0151/DR-RTC-MALI/2026',
          ).toMap(),
        );
    await open(tester);
    await tester.enterText(k('receipt-offer-number'), '0151/DR-RTC-MALI/2026');
    await tapKey(tester, 'receipt-offer-issue');
    expect(saying('déjà utilisé'), findsOneWidget);
    expect(find.text('Paiement enregistré'), findsOneWidget);
    expect(await stored(), isNull);
  });

  testWidgets('numéro hors du modèle : dit sur place, rien d\'émis', (
    tester,
  ) async {
    await series();
    await open(tester, scale: 1.6);
    await tester.enterText(k('receipt-offer-number'), '0152/DR/RTC-MALI/2026');
    await tapKey(tester, 'receipt-offer-issue');
    expect(tester.takeException(), isNull);
    expectWhole(tester, saying('doit suivre le modèle 0146/DR-RTC-MALI/2026'));
    expect(find.text('Paiement enregistré'), findsOneWidget);
    expect(await stored(), isNull);
  });

  testWidgets('rien pour un paiement annulé ni sans le droit', (tester) async {
    await open(tester, me: member(Role.caissierInterim, over: true));
    expect(find.text('Paiement enregistré'), findsNothing);
    await open(tester, me: member(Role.caissier, books: const ['b2']));
    expect(find.text('Paiement enregistré'), findsNothing);
    payment = pay(cancelled: true);
    await open(tester);
    expect(find.text('Paiement enregistré'), findsNothing);
  });

  testWidgets('400 px, texte à 1,6 : rien ne déborde, cibles de 48 px', (
    tester,
  ) async {
    await series();
    await open(tester, scale: 1.6);
    await expectUsable(tester, [
      'receipt-offer-number',
      'receipt-offer-issue',
      'receipt-offer-edit',
      'receipt-offer-later',
    ]);
  });
}
