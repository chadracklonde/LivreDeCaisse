import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart' show FirebaseException;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:livre_de_caisse/domain/debt.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/ui/debt_form.dart';

import '../domain/doc_fixtures.dart' show day;
import '../helpers/debt_screens.dart';
import '../helpers/gated_firestore.dart';
import '../helpers/receipt_screens.dart';

void main() {
  late GatedFirestore db;
  late DebtWorld world;
  DateTime? picked;
  final asked = <String>[];

  setUp(() async {
    db = GatedFirestore();
    world = DebtWorld(db);
    picked = null;
    asked.clear();
    await world.putBook(book('b1', 'Caisse'));
    await db.doc('$root/clients/c1').set({
      'name': 'Église Fictive',
      'address': '',
      'phone': '+243 000 000 001',
      'kind': 'supplier',
    });
  });

  Future<void> open(
    WidgetTester tester, {
    Debt? existing,
    DebtSide side = DebtSide.receivable,
    double scale = 1,
  }) => pumpOpener(
    tester,
    (context) => showDebtForm(
      context,
      me: member(Role.chargeFinances),
      workspaceId: ws,
      book: book('b1', 'Caisse'),
      debts: world.cash.debts,
      directory: world.cash.directory,
      side: side,
      existing: existing,
      pickDate: (_, {required initial, required help}) async {
        asked.add(help);
        return picked;
      },
      now: () => receiptNow,
    ),
    scale: scale,
  );

  Future<void> type(WidgetTester tester, String key, String text) async {
    await tester.ensureVisible(k(key));
    await tester.enterText(
      find.descendant(
        of: k(key),
        matching: find.byType(EditableText),
        matchRoot: true,
      ),
      text,
    );
    await frames(tester);
  }

  testWidgets('crée la dette ; la caisse ne bouge pas, et c\'est dit', (
    tester,
  ) async {
    await open(tester, side: DebtSide.payable);
    expect(saying('ne bouge pas la caisse'), findsOneWidget);
    expect(saying('Caisse'), findsWidgets);
    await type(tester, 'debt-party', 'Jean Fictif');
    await type(tester, 'debt-phone', '099');
    await tapKey(tester, 'debt-currency-usd');
    await type(tester, 'debt-amount', '80,50');
    await type(tester, 'debt-description', 'Avance');
    picked = DateTime(2026, 12, 31);
    await tapKey(tester, 'debt-due');
    await tapKey(tester, 'debt-save');
    expect(k('debt-save'), findsNothing);
    final d = (await world.all('debts')).single;
    expect(d['side'], 'payable');
    expect(d['party'], 'Jean Fictif');
    expect(d['clientId'], isNull);
    expect(d['phone'], '099');
    expect(d['currency'], 'USD');
    expect(d['amountCents'], 8050);
    expect(d['dateMs'], day(2026, 12, 22));
    expect(d['dueMs'], day(2026, 12, 31));
    expect(d['description'], 'Avance');
    expect(await world.all('operations'), isEmpty);
    expect(saying('Dette enregistrée'), findsOneWidget);
    await tester.pumpAndSettle(const Duration(seconds: 4));
  });

  testWidgets('tiers et montant obligatoires, bornes des textes', (
    tester,
  ) async {
    await open(tester);
    await tapKey(tester, 'debt-save');
    expect(find.text('Le nom du tiers est obligatoire.'), findsOneWidget);
    expect(find.text('Saisissez le montant.'), findsOneWidget);
    expect(await world.all('debts'), isEmpty);
    final description = tester.widget<TextField>(
      find.descendant(
        of: k('debt-description'),
        matching: find.byType(TextField),
      ),
    );
    expect(description.maxLength, 300);
  });

  testWidgets('échéance jamais avant la date, et facultative', (tester) async {
    await open(tester);
    await type(tester, 'debt-party', 'Jean');
    await type(tester, 'debt-amount', '10');
    expect(k('debt-due-clear'), findsNothing);
    picked = DateTime(2026, 12, 21);
    await tapKey(tester, 'debt-due');
    await tapKey(tester, 'debt-save');
    expect(
      find.text('L\'échéance ne peut pas être avant la date de la dette.'),
      findsOneWidget,
    );
    expect(await world.all('debts'), isEmpty);
    await tapKey(tester, 'debt-due-clear');
    await tapKey(tester, 'debt-save');
    expect((await world.all('debts')).single['dueMs'], isNull);
    await tester.pumpAndSettle(const Duration(seconds: 4));
  });

  testWidgets('date future refusée', (tester) async {
    await open(tester);
    await type(tester, 'debt-party', 'Jean');
    await type(tester, 'debt-amount', '10');
    picked = DateTime(2026, 12, 24);
    await tapKey(tester, 'debt-date');
    await tapKey(tester, 'debt-save');
    expect(find.text('La date ne peut pas dépasser demain.'), findsOneWidget);
    expect(await world.all('debts'), isEmpty);
  });

  testWidgets('tiers choisi dans le répertoire, puis nom retapé', (
    tester,
  ) async {
    await open(tester);
    await type(tester, 'debt-party', 'egli');
    await tapKey(tester, 'typeahead-option-0');
    expect(find.text('+243 000 000 001'), findsOneWidget);
    await type(tester, 'debt-amount', '10');
    await tapKey(tester, 'debt-save');
    expect((await world.all('debts')).single['clientId'], 'c1');
    await tester.pumpAndSettle(const Duration(seconds: 4));

    await open(tester);
    await type(tester, 'debt-party', 'egli');
    await tapKey(tester, 'typeahead-option-0');
    await type(tester, 'debt-party', 'Autre personne');
    await type(tester, 'debt-amount', '11');
    await tapKey(tester, 'debt-save');
    final other = (await world.all('debts'))
        .firstWhere((d) => d['amountCents'] == 1100);
    expect(other['clientId'], isNull);
    // Le numéro venait de la fiche abandonnée.
    expect(other['phone'], '');
    await tester.pumpAndSettle(const Duration(seconds: 4));
  });

  testWidgets('correction : ni sens ni devise, valeurs reprises', (
    tester,
  ) async {
    final d = debt(dueMs: day(2026, 12, 30));
    await world.put(d);
    await open(tester, existing: d);
    expect(k('debt-currency-usd'), findsNothing);
    expect(k('debt-side-payable'), findsNothing);
    await type(tester, 'debt-amount', '90');
    await tapKey(tester, 'debt-save');
    final after = (await world.all('debts')).single;
    expect(after['amountCents'], 9000);
    expect(after['dueMs'], day(2026, 12, 30));
    expect(after['rev'], 2);
    await tester.pumpAndSettle(const Duration(seconds: 4));
  });

  testWidgets('hors ligne : fermé dès la remise, « en attente d\'envoi »', (
    tester,
  ) async {
    await open(tester);
    await type(tester, 'debt-party', 'Jean');
    await type(tester, 'debt-amount', '10');
    final gate = db.gate = Completer<void>();
    // Double appui : une seule dette.
    final press = tester.widget<ButtonStyleButton>(k('debt-save')).onPressed!;
    press();
    press();
    await settle(tester);
    expect(world.debts.creates, 1);
    expect(k('debt-save'), findsNothing);
    expect(saying('Dette enregistrée'), findsNothing);
    await tester.pump(const Duration(seconds: 1));
    await frames(tester);
    expect(saying('en attente d\'envoi'), findsOneWidget);
    // Refusée au retour du réseau : c'est dit.
    gate.completeError(
      FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied'),
    );
    await settle(tester);
    await tester.pumpAndSettle(const Duration(seconds: 1));
    expect(saying('dette refusée'), findsOneWidget);
  });

  testWidgets('quitter une saisie demande confirmation', (tester) async {
    await open(tester);
    await type(tester, 'debt-party', 'Jean');
    await tapKey(tester, 'debt-form-cancel');
    expect(k('discard-keep'), findsOneWidget);
    await tapKey(tester, 'discard-keep');
    expect(k('debt-save'), findsOneWidget);
    await tapKey(tester, 'debt-form-cancel');
    await tapKey(tester, 'discard-confirm');
    expect(k('debt-save'), findsNothing);
  });

  testWidgets('400 px, texte à 160 %', (tester) async {
    await open(tester, scale: 1.6);
    picked = DateTime(2026, 12, 31);
    await tapKey(tester, 'debt-due');
    await expectUsable(tester, [
      'debt-side-receivable',
      'debt-side-payable',
      'debt-party',
      'debt-currency-usd',
      'debt-currency-cdf',
      'debt-amount',
      'debt-date',
      'debt-due',
      'debt-due-clear',
      'debt-description',
      'debt-form-cancel',
      'debt-save',
    ]);
  });
}
