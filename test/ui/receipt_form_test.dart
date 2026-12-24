import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:livre_de_caisse/data/operation_repository.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/receipt.dart';
import 'package:livre_de_caisse/ui/receipt_form.dart';

import '../domain/doc_fixtures.dart';
import '../helpers/receipt_screens.dart';
import '../helpers/whole_text.dart';

const _number = '0151/DR-RTC-MALI/2026';
const _model =
    'Le numéro doit suivre le modèle 0146/DR-RTC-MALI/2026 : quatre chiffres, '
    '/DR-RTC-MALI/, puis l\'année.';
const _words = 'Cent quatre-vingts dollars américains.';

void main() {
  late List<ReceiptDraft> sent;
  late Completer<String> server;
  late void Function(String id)? handOver;
  late Object? closed;
  DateTime? picked;

  setUp(() {
    sent = [];
    handOver = null;
    closed = 'ouvert';
    picked = null;
  });

  Future<String> issue(
    ReceiptDraft d, {
    required void Function(String id) onIssued,
  }) {
    sent.add(d);
    handOver = onIssued;
    return server.future;
  }

  Future<void> open(
    WidgetTester tester, {
    String number = _number,
    String payer = 'Fondation X',
    Future<String?> Function()? suggest,
    double scale = 1,
  }) {
    // Ici et non dans `setUp`, dont la zone n'a pas l'horloge du test.
    server = Completer<String>();
    return pumpOpener(tester, (context) async {
      closed = await showReceiptForm(
        context,
        draft: ReceiptDraft(
          number: number,
          dateMs: day(2026, 12, 22),
          payer: payer,
          purpose: 'Diffusion de spots',
          amountWords: _words,
        ),
        currency: Currency.usd,
        amountCents: 18000,
        sourceDateMs: day(2025, 12, 1),
        suggestNumber: suggest,
        issue: issue,
        pickDate: (_, {required initial, required help}) async => picked,
        now: () => receiptNow,
      );
    }, scale: scale);
  }

  testWidgets('valeurs proposées, envoyées telles quelles', (tester) async {
    await open(tester);
    expect(typed(tester, 'receipt-number'), _number);
    expect(typed(tester, 'receipt-payer'), 'Fondation X');
    expect(typed(tester, 'receipt-purpose'), 'Diffusion de spots');
    expect(typed(tester, 'receipt-words'), _words);
    expect(saying('180,00 \$'), findsOneWidget);
    await tapKey(tester, 'receipt-submit');
    final d = sent.single;
    expect(
      (d.number, d.dateMs, d.payer, d.purpose, d.amountWords),
      (_number, day(2026, 12, 22), 'Fondation X', 'Diffusion de spots', _words),
    );
  });

  testWidgets('ouvert et occupé jusqu\'à la remise, puis annoncé', (
    tester,
  ) async {
    await open(tester);
    await tapKey(tester, 'receipt-submit');
    await tester.pump(const Duration(seconds: 3));
    expect(k('receipt-busy'), findsOneWidget);
    expect(enabled(tester, 'receipt-submit'), isFalse);
    expect(enabled(tester, 'receipt-close'), isFalse);
    expect(tester.widget<TextField>(k('receipt-number')).enabled, isFalse);
    expect(saying('émis'), findsNothing);
    // Le retour du téléphone ne la ferme pas non plus.
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(k('receipt-busy'), findsOneWidget);

    handOver!('p1-1');
    await frames(tester);
    expect(k('receipt-number'), findsNothing);
    expect(closed, 'p1-1');
    server.complete('p1-1');
    await frames(tester);
    expect(find.text('Reçu n° $_number émis.'), findsOneWidget);
    expect(sent, hasLength(1));
  });

  testWidgets('hors ligne : dit en attente, jamais « émis »', (tester) async {
    await open(tester);
    await tapKey(tester, 'receipt-submit');
    handOver!('p1-1');
    await frames(tester);
    await tester.pump(const Duration(seconds: 1));
    await frames(tester);
    expect(find.text('Reçu n° $_number émis.'), findsNothing);
    expect(saying('en attente d\'envoi'), findsOneWidget);
    // Refusé bien plus tard : dit, et reste jusqu'à sa fermeture.
    server.completeError(const OperationException('Reçu refusé.'));
    await tester.pumpAndSettle(const Duration(seconds: 10));
    expect(saying('Reçu n° $_number : reçu refusé.'), findsOneWidget);
  });

  testWidgets('refus avant la remise : dit sur place, la saisie reste', (
    tester,
  ) async {
    await open(tester);
    await tester.enterText(k('receipt-payer'), 'Mme Y');
    await tapKey(tester, 'receipt-submit');
    server.completeError(
      const OperationException('Le numéro $_number est déjà utilisé.'),
    );
    await settle(tester);
    expect(k('receipt-error'), findsOneWidget);
    expect(typed(tester, 'receipt-payer'), 'Mme Y');
    expect(enabled(tester, 'receipt-submit'), isTrue);
    server = Completer<String>();
    await tapKey(tester, 'receipt-submit');
    expect(sent, hasLength(2));
    expect(k('receipt-error'), findsNothing);
  });

  testWidgets('champs vides : signalés, rien n\'est envoyé', (tester) async {
    await open(tester, payer: '');
    await tapKey(tester, 'receipt-submit');
    expect(find.text('Saisissez le nom du payeur.'), findsOneWidget);
    await tester.enterText(k('receipt-payer'), 'Mme Y');
    await tester.enterText(k('receipt-number'), '  ');
    await tapKey(tester, 'receipt-submit');
    expect(find.text('Saisissez le numéro du reçu.'), findsOneWidget);
    expect(find.text('Saisissez le nom du payeur.'), findsNothing);
    expect(sent, isEmpty);
    await tester.enterText(k('receipt-number'), ' 0007/DR-RTC-MALI/2026 ');
    await tapKey(tester, 'receipt-submit');
    expect(sent.single.number, '0007/DR-RTC-MALI/2026');
  });

  testWidgets('numéro hors du modèle : dit sous le numéro, avant les autres '
      'champs', (tester) async {
    await open(tester, payer: '', scale: 1.6);
    InputDecoration decoration(String key) =>
        tester.widget<TextField>(k(key)).decoration!;
    expect(decoration('receipt-number').hintText, '0146/DR-RTC-MALI/2026');
    await tester.enterText(k('receipt-number'), '0151/DR/RTC-MALI/2026');
    await tapKey(tester, 'receipt-submit');
    expect(decoration('receipt-number').errorText, _model);
    expect(decoration('receipt-payer').errorText, isNull);
    expect(tester.takeException(), isNull);
    expectWhole(tester, find.text(_model));
    expect(sent, isEmpty);
    await tester.enterText(k('receipt-number'), _number);
    await tapKey(tester, 'receipt-submit');
    expect(find.text('Saisissez le nom du payeur.'), findsOneWidget);
  });

  testWidgets('somme en lettres : gardée telle quelle, recalculée si vidée', (
    tester,
  ) async {
    await open(tester);
    await tester.enterText(k('receipt-words'), 'Cent huitante dollars.');
    await tester.tap(k('receipt-payer'));
    await tester.pumpAndSettle();
    expect(typed(tester, 'receipt-words'), 'Cent huitante dollars.');
    await tester.enterText(k('receipt-words'), '');
    await tester.tap(k('receipt-payer'));
    await tester.pumpAndSettle();
    expect(typed(tester, 'receipt-words'), _words);
    // Vidée puis validée aussitôt.
    await tester.enterText(k('receipt-words'), ' ');
    await tapKey(tester, 'receipt-submit');
    expect(sent.single.amountWords, _words);
  });

  testWidgets('date d\'une autre année : le numéro reste, avec un avis', (
    tester,
  ) async {
    await open(tester);
    expect(k('receipt-year-hint'), findsNothing);
    picked = DateTime(2025, 12, 31);
    await tapKey(tester, 'receipt-date');
    expect(typed(tester, 'receipt-number'), _number);
    expect(
      find.text(
        'Ce numéro porte l\'année 2026, mais le reçu est daté de 2025. '
        'Vérifiez-le.',
      ),
      findsOneWidget,
    );
    await tester.enterText(k('receipt-number'), '0900/DR-RTC-MALI/2025');
    await tester.pump();
    expect(k('receipt-year-hint'), findsNothing);

    picked = DateTime(2025, 11, 30);
    await tapKey(tester, 'receipt-date');
    await tapKey(tester, 'receipt-submit');
    expect(saying('avant le 01/12/2025'), findsOneWidget);
    expect(sent, isEmpty);
  });

  testWidgets('numéro cherché : proposé, sans écraser une saisie', (
    tester,
  ) async {
    final found = Completer<String?>();
    await open(tester, number: '', suggest: () => found.future);
    expect(saying('Recherche du dernier numéro'), findsOneWidget);
    found.complete(_number);
    await tester.pumpAndSettle();
    expect(typed(tester, 'receipt-number'), _number);

    final late_ = Completer<String?>();
    await open(tester, number: '', suggest: () => late_.future);
    await tester.enterText(k('receipt-number'), '9/X');
    late_.complete(_number);
    await tester.pumpAndSettle();
    expect(typed(tester, 'receipt-number'), '9/X');
  });

  testWidgets('série inconnue : le numéro est demandé', (tester) async {
    await open(tester, number: '', suggest: () async => null);
    expect(typed(tester, 'receipt-number'), '');
    expect(saying('Dernier numéro inconnu'), findsOneWidget);
    await tapKey(tester, 'receipt-close');
    expect(closed, isNull);
    expect(sent, isEmpty);
  });

  testWidgets('400 px, texte à 1,6 : rien ne déborde, cibles de 48 px', (
    tester,
  ) async {
    await open(tester, payer: '', scale: 1.6);
    await tapKey(tester, 'receipt-submit');
    await expectUsable(tester, [
      'receipt-number',
      'receipt-date',
      'receipt-payer',
      'receipt-purpose',
      'receipt-words',
      'receipt-close',
      'receipt-submit',
    ]);
  });

  testWidgets('saisie en cours : « Annuler » et le retour demandent', (
    tester,
  ) async {
    await open(tester, scale: 1.6);
    await tester.enterText(k('receipt-payer'), 'Mme Y');
    await tapKey(tester, 'receipt-close');
    expect(find.text('Abandonner cette saisie ?'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tapKey(tester, 'discard-keep');
    expect(typed(tester, 'receipt-payer'), 'Mme Y');

    await tester.binding.handlePopRoute();
    await frames(tester);
    expect(k('discard-confirm'), findsOneWidget);
    await tapKey(tester, 'discard-confirm');
    expect(k('receipt-number'), findsNothing);
    expect(closed, isNull);
    expect(sent, isEmpty);
  });

  testWidgets('une date changée est une saisie', (tester) async {
    picked = DateTime.utc(2026, 12, 20);
    await open(tester);
    await tapKey(tester, 'receipt-date');
    await tapKey(tester, 'receipt-close');
    expect(k('discard-keep'), findsOneWidget);
  });

  testWidgets('rien de saisi, numéro proposé trouvé : ferme sans question', (
    tester,
  ) async {
    for (final back in [false, true]) {
      await open(tester, number: '', suggest: () async => _number);
      expect(typed(tester, 'receipt-number'), _number);
      if (back) {
        await tester.binding.handlePopRoute();
        await frames(tester);
      } else {
        await tapKey(tester, 'receipt-close');
      }
      expect(k('discard-keep'), findsNothing);
      expect(k('receipt-number'), findsNothing);
    }
  });
}
