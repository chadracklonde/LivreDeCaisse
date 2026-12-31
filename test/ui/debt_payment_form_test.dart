import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart' show FirebaseException;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:livre_de_caisse/data/outbox.dart';
import 'package:livre_de_caisse/domain/debt.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/operation.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/ui/debt_detail_page.dart';
import 'package:livre_de_caisse/ui/refused_entries_page.dart';

import '../helpers/debt_screens.dart';
import '../helpers/gated_firestore.dart';
import '../helpers/receipt_screens.dart';

/// Le formulaire s'ouvre depuis la fiche, qui lui donne l'état à jour.
void main() {
  late GatedFirestore db;
  late Outbox box;
  late DebtWorld world;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    box = Outbox(await SharedPreferences.getInstance());
    db = GatedFirestore();
    world = DebtWorld(db, outbox: box);
    await world.putBook(book('b1', 'Caisse'));
    await world.putRate();
  });

  Future<void> open(WidgetTester tester, {Member? me, double scale = 1}) async {
    await pumpHome(
      tester,
      DebtDetailPage(
        bookId: 'b1',
        debtId: 'd1',
        member: ValueNotifier(me ?? member(Role.caissier)),
        workspaceId: ws,
        cash: world.cash,
        pickDate: (_, {required initial, required help}) async => null,
        now: () => receiptNow,
      ),
      scale: scale,
    );
    await settle(tester);
  }

  Finder field(String key) =>
      find.descendant(of: k(key), matching: find.byType(EditableText));

  String amount(WidgetTester tester) =>
      tester.widget<EditableText>(field('repay-amount')).controller.text;

  Future<void> enter(WidgetTester tester, String text) async {
    await tester.enterText(field('repay-amount'), text);
    await frames(tester);
  }

  testWidgets('un caissier rembourse ; montant prérempli au reste dû', (
    tester,
  ) async {
    await world.put(debt());
    await world.putPaid('d1', repayment('o1', 3000));
    await open(tester);
    await tapKey(tester, 'debt-pay');
    expect(amount(tester), '50');
    expect(find.text('Joindre une photo'), findsNothing);
    await enter(tester, '20');
    // Double appui : un seul remboursement.
    final press = tester.widget<ButtonStyleButton>(k('repay-save')).onPressed!;
    press();
    press();
    await settle(tester);
    expect(world.debts.pays, 1);
    expect(k('repay-save'), findsNothing);
    expect(saying('Reste : 30,00 \$'), findsOneWidget);
    final op = (await world.all('operations'))
        .firstWhere((o) => o['amountCents'] == 2000);
    expect(op['kind'], 'in');
    expect(op['categoryId'], 'autre');
    expect(op['hasAttachment'], false);
    expect(op['rateX100'], 284550);
    await tester.pumpAndSettle(const Duration(seconds: 4));
  });

  testWidgets('au-delà du reste confirmé : refusé dans le champ', (
    tester,
  ) async {
    await world.put(debt());
    await open(tester);
    await tapKey(tester, 'debt-pay');
    await enter(tester, '80,01');
    await tapKey(tester, 'repay-save');
    expect(saying('Il ne reste que 80,00 \$ à rembourser.'), findsOneWidget);
    expect(world.debts.pays, 0);
  });

  testWidgets('reste non confirmé : rien de proposé, confirmation demandée '
      'au-delà', (tester) async {
    await world.put(debt());
    await world.putPaid('d1', repayment('o1', 3000));
    world.debts.offline = true;
    await open(tester);
    await tapKey(tester, 'debt-pay');
    expect(amount(tester), isEmpty);
    expect(k('repay-unconfirmed'), findsOneWidget);
    await enter(tester, '60');
    await tapKey(tester, 'repay-save');
    expect(saying('50,00 \$'), findsWidgets);
    await tapKey(tester, 'repay-over-fix');
    expect(world.debts.pays, 0);
    expect(k('repay-save'), findsOneWidget);
    await tapKey(tester, 'repay-save');
    await tapKey(tester, 'repay-over-save');
    expect(world.debts.pays, 1);
    expect(k('repay-save'), findsNothing);
    await tester.pumpAndSettle(const Duration(seconds: 4));
  });

  testWidgets('reste non confirmé : aucune question sous le reste connu', (
    tester,
  ) async {
    await world.put(debt());
    world.debts.offline = true;
    await open(tester);
    await tapKey(tester, 'debt-pay');
    await enter(tester, '80');
    await tapKey(tester, 'repay-save');
    expect(k('repay-over-save'), findsNothing);
    expect(world.debts.pays, 1);
    await tester.pumpAndSettle(const Duration(seconds: 4));
  });

  testWidgets('reste qui n\'est plus confirmé : montant proposé retiré', (
    tester,
  ) async {
    await world.put(debt());
    await open(tester);
    await tapKey(tester, 'debt-pay');
    expect(amount(tester), '80');
    // Le réseau tombe ; un remboursement d'un collègue peut manquer.
    world.debts.offline = true;
    await world.put(debt(phone: '099'));
    await settle(tester);
    expect(k('repay-unconfirmed'), findsOneWidget);
    expect(amount(tester), isEmpty);
    await tapKey(tester, 'repay-save');
    expect(find.text('Saisissez le montant.'), findsOneWidget);
    expect(world.debts.pays, 0);
    // Confirmé à nouveau : proposé à nouveau.
    world.debts.offline = false;
    await world.put(debt(phone: '098'));
    await settle(tester);
    expect(amount(tester), '80');
    // Un montant saisi, lui, reste.
    await enter(tester, '25');
    world.debts.offline = true;
    await world.put(debt(phone: '097'));
    await settle(tester);
    expect(amount(tester), '25');
  });

  for (final (what, changed, note) in [
    (
      'dans l\'autre devise',
      repayment('o1', 8000, currency: Currency.cdf),
      'Un remboursement a changé de devise : à examiner.',
    ),
    (
      'dans l\'autre sens',
      repayment('o1', 8000, kind: OpKind.sortie),
      'Un remboursement a changé de sens : à examiner.',
    ),
  ]) {
    testWidgets(
      'remboursée puis corrigée $what : rien de proposé, à examiner',
      (tester) async {
        await world.put(debt());
        await world.putPaid('d1', repayment('o1', 8000));
        await open(tester);
        expect(k('debt-pay'), findsNothing);
        await world.putPaid('d1', changed);
        await settle(tester);
        await tapKey(tester, 'debt-pay');
        expect(amount(tester), isEmpty);
        expect(k('repay-unconfirmed'), findsNothing);
        expect(
          find.descendant(
            of: k('repay-review'),
            matching: saying(note),
            matchRoot: true,
          ),
          findsOneWidget,
        );
        await tapKey(tester, 'repay-save');
        expect(find.text('Saisissez le montant.'), findsOneWidget);
        expect(world.debts.pays, 0);
      },
    );
  }

  testWidgets('corrigée pendant la saisie : montant proposé retiré', (
    tester,
  ) async {
    await world.put(debt());
    await world.putPaid('d1', repayment('o1', 3000));
    await open(tester);
    await tapKey(tester, 'debt-pay');
    expect(amount(tester), '50');
    expect(k('repay-review'), findsNothing);
    await world.putPaid('d1', repayment('o1', 3000, currency: Currency.cdf));
    await settle(tester);
    expect(amount(tester), isEmpty);
    expect(k('repay-review'), findsOneWidget);
  });

  testWidgets('dit de ne pas ressaisir un argent déjà dans le livre', (
    tester,
  ) async {
    await world.put(debt());
    await open(tester);
    await tapKey(tester, 'debt-pay');
    expect(
      saying('Si cet argent est déjà noté dans le livre, ne le saisissez pas'),
      findsOneWidget,
    );
  });

  testWidgets('correction en attente : question au-delà, puis enregistré', (
    tester,
  ) async {
    await world.put(debt());
    world.debts.editPending = true;
    await open(tester);
    await tapKey(tester, 'debt-pay');
    await enter(tester, '90');
    await tapKey(tester, 'repay-save');
    await tapKey(tester, 'repay-over-save');
    expect(k('repay-save'), findsNothing);
    expect((await world.all('operations')).single['amountCents'], 9000);
    await tester.pumpAndSettle(const Duration(seconds: 4));
  });

  testWidgets('sans taux du jour : rien ne s\'enregistre, et c\'est dit', (
    tester,
  ) async {
    for (final r in (await db.collection('$root/rates').get()).docs) {
      await r.reference.delete();
    }
    await world.put(debt());
    await open(tester);
    await tapKey(tester, 'debt-pay');
    expect(saying('Aucun taux du jour'), findsOneWidget);
    expect(enabled(tester, 'repay-save'), isFalse);
  });

  testWidgets('dette à payer : une sortie, et pas de reçu', (tester) async {
    await world.put(debt(side: DebtSide.payable));
    await open(tester);
    await tapKey(tester, 'debt-pay');
    await tapKey(tester, 'repay-save');
    final op = (await world.all('operations')).single;
    expect(op['kind'], OpKind.sortie.code);
    expect(find.text('Faire un reçu'), findsNothing);
    expect(k('debt-pay'), findsNothing); // entièrement remboursée
    await tester.pumpAndSettle(const Duration(seconds: 4));
  });

  testWidgets(
    'hors ligne puis refusé : dans les saisies refusées, avec le nom',
    (tester) async {
      await world.put(debt());
      await open(tester);
      await tapKey(tester, 'debt-pay');
      await enter(tester, '30');
      await tester.enterText(k('repay-note'), 'Remis au guichet');
      final gate = db.gate = Completer<void>();
      await tapKey(tester, 'repay-save');
      // Fermé sans attendre le serveur.
      expect(k('repay-save'), findsNothing);
      await tester.pump(const Duration(seconds: 1));
      await frames(tester);
      expect(saying('en attente d\'envoi'), findsOneWidget);
      gate.completeError(
        FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied'),
      );
      await settle(tester);
      await tester.pumpAndSettle(const Duration(seconds: 1));
      expect(
        plain(box.refused.single.label),
        'Remboursement de 30,00 \$ — Jean Fictif',
      );

      await pumpHome(
        tester,
        RefusedEntriesPage(outbox: box, uid: Role.caissier.name),
      );
      await settle(tester);
      expect(saying('Remboursement de 30,00 \$ — Jean Fictif'), findsOneWidget);
      expect(saying('Note : Remis au guichet'), findsOneWidget);
    },
  );

  testWidgets('dette classée entre-temps : refusé sur place, saisie gardée', (
    tester,
  ) async {
    await world.put(debt());
    await open(tester);
    await tapKey(tester, 'debt-pay');
    await enter(tester, '30');
    await world.put(debt(status: DebtStatus.closed));
    await settle(tester);
    await tapKey(tester, 'repay-save');
    expect(k('repay-error'), findsOneWidget);
    expect(amount(tester), '30');
    expect(await world.all('operations'), isEmpty);
  });

  testWidgets('400 px, texte à 160 %', (tester) async {
    await world.put(debt());
    world.debts.offline = true;
    await open(tester, scale: 1.6);
    await tapKey(tester, 'debt-pay');
    await expectUsable(tester, [
      'repay-amount',
      'repay-category',
      'repay-date',
      'repay-note',
      'repay-cancel',
      'repay-save',
    ]);
    await enter(tester, '90');
    await tapKey(tester, 'repay-save');
    await expectUsable(tester, ['repay-over-fix', 'repay-over-save']);
  });

  testWidgets('saisie en cours : Retour demande avant de l\'effacer', (
    tester,
  ) async {
    await world.put(debt());
    await open(tester);
    await tapKey(tester, 'debt-pay');
    await tester.enterText(find.byKey(const Key('repay-amount')), '20');
    await tester.pump();
    {
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('discard-keep')), findsOneWidget);
      await tester.tap(find.byKey(const Key('discard-keep')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('repay-amount')), findsOneWidget);
    }
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('discard-confirm')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('repay-amount')), findsNothing);
  });
}
