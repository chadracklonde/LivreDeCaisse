import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:livre_de_caisse/data/organization_repository.dart';
import 'package:livre_de_caisse/domain/debt.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/operation.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/ui/debts_page.dart';

import '../domain/doc_fixtures.dart' show day;
import '../helpers/debt_screens.dart';
import '../helpers/gated_firestore.dart';
import '../helpers/receipt_screens.dart';

void main() {
  late GatedFirestore db;
  late DebtWorld world;
  late ValueNotifier<Member> me;

  setUp(() async {
    db = GatedFirestore();
    world = DebtWorld(db);
    me = ValueNotifier(member(Role.chargeFinances));
    await world.putBook(book('b1', 'Caisse'));
    await world.putRate();
  });

  Future<void> open(
    WidgetTester tester, {
    Size size = tall,
    double scale = 1,
  }) async {
    await pumpHome(
      tester,
      Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => ValueListenableBuilder<Member>(
                  valueListenable: me,
                  builder: (_, m, _) => DebtsPage(
                    me: m,
                    workspaceId: ws,
                    cash: world.cash,
                    organizations: OrganizationRepository(db),
                    pickDate: (_, {required initial, required help}) async =>
                        null,
                    now: () => receiptNow,
                  ),
                ),
              ),
            ),
            child: const Text('ouvrir'),
          ),
        ),
      ),
      size: size,
      scale: scale,
    );
    await tester.tap(find.text('ouvrir'));
    await settle(tester);
    await settle(tester);
  }

  Future<void> openDebt(WidgetTester tester, [String id = 'd1']) async {
    await tapKey(tester, 'debt-$id');
    await settle(tester);
  }

  double top(WidgetTester tester, String key) => tester.getTopLeft(k(key)).dy;

  group('liste', () {
    testWidgets('un seul livre : pas de choix ; deux onglets', (tester) async {
      await world.put(debt());
      await world.put(debt(id: 'd2', side: DebtSide.payable, party: 'Régie'));
      await open(tester);
      expect(k('debts-book'), findsNothing);
      expect(saying('Livre : Caisse'), findsOneWidget);
      expect(k('debt-d1'), findsOneWidget);
      expect(k('debt-d2'), findsNothing);
      await tapKey(tester, 'debts-tab-payable');
      expect(k('debt-d1'), findsNothing);
      expect(k('debt-d2'), findsOneWidget);
      expect(world.debts.asked, [('b1', false)]);
    });

    testWidgets('plusieurs livres : on choisit, une seule liste lue', (
      tester,
    ) async {
      me.value = member(Role.chargeFinances, books: const ['b1', 'b2']);
      await world.putBook(book('b2', 'Studio'));
      await world.put(debt());
      await world.put(debt(id: 'd2', bookId: 'b2', party: 'Régie'));
      await open(tester);
      expect(k('debt-d1'), findsOneWidget);
      await tapKey(tester, 'debts-book');
      await tester.tap(find.text('Studio').last);
      await settle(tester);
      expect(k('debt-d1'), findsNothing);
      expect(k('debt-d2'), findsOneWidget);
      expect(world.debts.asked, [('b1', false), ('b2', false)]);
    });

    for (final (what, op) in [
      ('de devise', repayment('o1', 3000, currency: Currency.cdf)),
      ('de sens', repayment('o1', 3000, kind: OpKind.sortie)),
    ]) {
      testWidgets('remboursement qui a changé $what : total à confirmer', (
        tester,
      ) async {
        await world.put(debt());
        await world.putPaid('d1', op);
        await open(tester);
        expect(saying('a changé $what'), findsOneWidget);
        expect(
          saying('Total restant à encaisser (à confirmer)'),
          findsOneWidget,
        );
      });
    }

    testWidgets('total restant par devise, retards en premier', (tester) async {
      await world.put(debt(id: 'plus-tard', dueMs: day(2026, 12, 30)));
      // Échéance la plus ancienne, mais déjà remboursée : pas en retard.
      await world.put(debt(id: 'soldee', dueMs: day(2026, 12, 2)));
      await world.putPaid('soldee', repayment('o1', 8000));
      await world.put(debt(id: 'retard', dueMs: day(2026, 12, 21)));
      await world.put(
        debt(id: 'francs', currency: Currency.cdf, amountCents: 500000),
      );
      await world.putPaid('retard', repayment('o2', 3000));
      await open(tester);
      String total(String code) =>
          plain(tester.widget<Text>(k('debts-total-$code')).data!);
      expect(total('USD'), '130,00 \$');
      expect(total('CDF'), '5 000 FC');
      expect(
        find.descendant(of: k('debt-retard'), matching: saying('En retard')),
        findsOneWidget,
      );
      expect(saying('En retard'), findsOneWidget);
      expect(top(tester, 'debt-retard'), lessThan(top(tester, 'debt-soldee')));
      expect(
        top(tester, 'debt-plus-tard'),
        lessThan(top(tester, 'debt-francs')),
      );
    });

    testWidgets(
      'non confirmé : dit, total compris ; vide n\'est pas « aucune »',
      (tester) async {
        world.debts.offline = true;
        await open(tester);
        expect(saying('Aucune dette'), findsNothing);
        expect(k('debts-not-received'), findsOneWidget);
        await world.put(debt(dueMs: day(2026, 12, 2)));
        await settle(tester);
        expect(
          find.descendant(
            of: k('debt-d1'),
            matching: saying('Reste à confirmer'),
          ),
          findsOneWidget,
        );
        expect(saying('à confirmer)'), findsOneWidget);
        expect(saying('En retard'), findsNothing);
      },
    );

    testWidgets('vide confirmé, et liste illisible à réessayer', (
      tester,
    ) async {
      await open(tester);
      expect(saying('Aucune dette à encaisser'), findsOneWidget);
      world.debts.failing = true;
      await open(tester);
      expect(saying('Aucune dette'), findsNothing);
      world.debts.failing = false;
      await tapKey(tester, 'debts-retry');
      expect(saying('Aucune dette à encaisser'), findsOneWidget);
    });

    testWidgets('livre illisible : pas « aucun livre », et à réessayer', (
      tester,
    ) async {
      world.books.failing = true;
      await open(tester);
      expect(saying('Aucun livre'), findsNothing);
      expect(saying('Impossible de charger les livres'), findsOneWidget);
      world.books.failing = false;
      await tapKey(tester, 'debts-retry');
      await settle(tester);
      expect(saying('Livre : Caisse'), findsOneWidget);
    });

    testWidgets('dettes classées : lues seulement à la demande', (
      tester,
    ) async {
      await world.put(debt(id: 'c1', status: DebtStatus.closed));
      await world.put(debt(id: 'c2', status: DebtStatus.cancelled));
      await open(tester);
      expect(k('debt-c1'), findsNothing);
      expect(world.debts.asked, [('b1', false)]);
      expect(find.text('Voir les dettes classées'), findsOneWidget);
      await tapKey(tester, 'debts-closed');
      expect(world.debts.asked.last, ('b1', true));
      expect(
        find.descendant(of: k('debt-c1'), matching: saying('Classée')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: k('debt-c2'), matching: saying('Annulée')),
        findsOneWidget,
      );
      expect(k('debts-total-USD'), findsNothing);
      await tapKey(tester, 'debts-closed');
      expect(k('debt-c1'), findsNothing);
    });

    testWidgets('double appui sur « Nouvelle dette » : un formulaire', (
      tester,
    ) async {
      await open(tester);
      final press = tester.widget<ButtonStyleButton>(k('debts-add')).onPressed!;
      press();
      press();
      await settle(tester);
      expect(k('debt-save'), findsOneWidget);
    });

    testWidgets('créer : Chargé oui, Caissier et livre archivé non', (
      tester,
    ) async {
      await open(tester);
      expect(k('debts-add'), findsOneWidget);
      await tapKey(tester, 'debts-tab-payable');
      await tapKey(tester, 'debts-add');
      expect(saying('Nouvelle dette'), findsWidgets);
      expect(
        tester
            .widget<ChoiceChip>(
              find.descendant(
                of: k('debt-side-payable'),
                matching: find.byType(ChoiceChip),
              ),
            )
            .selected,
        isTrue,
      );
      me = ValueNotifier(member(Role.caissier));
      await open(tester);
      expect(k('debts-add'), findsNothing);
      me = ValueNotifier(member(Role.directeur));
      await world.putBook(book('b1', 'Caisse', archived: true));
      await open(tester);
      expect(k('debts-add'), findsNothing);
    });

    for (final (name, lost) in [
      ('dernier livre retiré', member(Role.chargeFinances, books: const [])),
      ('intérim terminé', member(Role.caissierInterim, over: true)),
    ]) {
      testWidgets('$name : page et fiche fermées', (tester) async {
        await world.put(debt());
        await open(tester);
        await openDebt(tester);
        expect(saying('Reste : 80,00 \$'), findsWidgets);
        me.value = lost;
        await settle(tester);
        await tester.pumpAndSettle();
        expect(find.byType(DebtsPage), findsNothing);
        expect(saying('80,00'), findsNothing);
        expect(find.text('ouvrir'), findsOneWidget);
      });
    }
  });

  group('formulaire ouvert', () {
    final pay = member(Role.caissier, books: const ['b1', 'b2']);
    final other = member(Role.chargeFinances, books: const ['b2']);

    setUp(() async {
      me.value = member(Role.chargeFinances, books: const ['b1', 'b2']);
      await world.putBook(book('b2', 'Studio'));
      await world.put(debt());
    });

    for (final (name, lost) in [
      ('droit retiré', pay),
      ('livre retiré', other),
    ]) {
      testWidgets('création, $name : formulaire fermé, et dit', (tester) async {
        await open(tester);
        await tapKey(tester, 'debts-add');
        await tester.enterText(
          find.descendant(
            of: k('debt-party'),
            matching: find.byType(EditableText),
          ),
          'Jean',
        );
        me.value = lost;
        await settle(tester);
        await tester.pumpAndSettle();
        expect(k('debt-save'), findsNothing);
        expect(find.byType(DebtsPage), findsOneWidget);
        expect(saying('Formulaire fermé'), findsOneWidget);
      });

      testWidgets('correction, $name : formulaire fermé', (tester) async {
        await open(tester);
        await openDebt(tester);
        await tapKey(tester, 'debt-edit');
        expect(k('debt-save'), findsOneWidget);
        me.value = lost;
        await settle(tester);
        await tester.pumpAndSettle();
        expect(k('debt-save'), findsNothing);
        expect(find.byType(DebtsPage, skipOffstage: false), findsOneWidget);
        // Le droit perdu ferme le formulaire, le livre perdu la fiche aussi.
        expect(
          find.text('Rembourser'),
          identical(lost, pay) ? findsOneWidget : findsNothing,
        );
      });
    }
  });

  testWidgets('fiche, livre illisible : pas dit retiré', (tester) async {
    await world.put(debt());
    await open(tester);
    await openDebt(tester);
    await db.doc('$root/books/b1').set({'name': 5});
    await settle(tester);
    await tester.pumpAndSettle();
    expect(saying('ne vous est plus accessible'), findsNothing);
    expect(saying('Ce livre ne peut pas être lu'), findsOneWidget);
  });

  group('fiche', () {
    testWidgets('remboursements avec date, montant et auteur', (tester) async {
      await world.put(debt(phone: '099 000', dueMs: day(2026, 12, 30)));
      await world.putPaid('d1', repayment('o1', 3000));
      await world.putPaid('d1', repayment('o2', 1000, dayOfMonth: 21));
      await open(tester);
      await openDebt(tester);
      expect(saying('Reste : 40,00 \$'), findsOneWidget);
      expect(saying('099 000'), findsOneWidget);
      expect(saying('30/12/2026'), findsWidgets);
      final row = k('debt-payment-o1');
      for (final part in ['20/12/2026', '30,00 \$', 'Bola']) {
        expect(
          find.descendant(of: row, matching: saying(part)),
          findsOneWidget,
          reason: part,
        );
      }
      expect(
        top(tester, 'debt-payment-o2'),
        lessThan(top(tester, 'debt-payment-o1')),
      );
      // Supprimé dans le livre : le reste remonte aussitôt.
      await world.putPaid(
        'd1',
        repayment('o1', 3000, status: OpStatus.deleted),
      );
      await settle(tester);
      expect(row, findsNothing);
      expect(saying('Reste : 70,00 \$'), findsOneWidget);
    });

    testWidgets('autre devise, autre sens, trop remboursé', (tester) async {
      await world.put(debt());
      await world.putPaid('d1', repayment('o1', 10000));
      await world.putPaid('d1', repayment('o2', 500, currency: Currency.cdf));
      await world.putPaid('d1', repayment('o3', 500, kind: OpKind.sortie));
      await open(tester);
      await openDebt(tester);
      expect(
        find.text('Un remboursement a changé de devise : à examiner.'),
        findsOneWidget,
      );
      expect(
        find.text('Un remboursement a changé de sens : à examiner.'),
        findsOneWidget,
      );
      expect(saying('Remboursée en trop : 20,00 \$'), findsOneWidget);
      expect(saying('-20,00'), findsNothing);
      expect(k('debt-pay'), findsNothing);
    });

    testWidgets('incomplet : « Reste à confirmer », jamais « aucun »', (
      tester,
    ) async {
      await world.put(debt());
      world.debts.offline = true;
      await open(tester);
      await openDebt(tester);
      expect(saying('Reste à confirmer'), findsOneWidget);
      expect(saying('Aucun remboursement'), findsNothing);
      expect(saying('Entièrement'), findsNothing);
      expect(k('debt-pay'), findsOneWidget);
    });

    testWidgets('correction en attente : « Reste à confirmer » partout', (
      tester,
    ) async {
      await world.put(debt());
      world.debts.editPending = true;
      await open(tester);
      expect(
        find.descendant(
          of: k('debt-d1'),
          matching: saying('Reste à confirmer'),
        ),
        findsOneWidget,
      );
      await openDebt(tester);
      expect(saying('Reste à confirmer'), findsOneWidget);
      await tapKey(tester, 'debt-close');
      expect(saying('Ce reste est à confirmer'), findsOneWidget);
      await tapKey(tester, 'debt-close-no');
      await tapKey(tester, 'debt-pay');
      expect(k('repay-unconfirmed'), findsOneWidget);
    });

    for (final (name, who, d, archived, shown) in [
      ('caissier', member(Role.caissier), debt(), false, true),
      ('intérim en période', member(Role.caissierInterim), debt(), false, true),
      (
        'dette classée',
        member(Role.directeur),
        debt(status: DebtStatus.closed),
        false,
        false,
      ),
      ('livre archivé', member(Role.directeur), debt(), true, false),
    ]) {
      testWidgets('« Rembourser », $name : ${shown ? 'oui' : 'non'}', (
        tester,
      ) async {
        me = ValueNotifier(who);
        await world.putBook(book('b1', 'Caisse', archived: archived));
        await world.put(d);
        await open(tester);
        if (d.status != DebtStatus.open) await tapKey(tester, 'debts-closed');
        await openDebt(tester);
        expect(saying('Jean Fictif'), findsWidgets);
        expect(k('debt-pay'), shown ? findsOneWidget : findsNothing);
      });
    }

    testWidgets('caissier : ni corriger, ni classer, ni annuler', (
      tester,
    ) async {
      me = ValueNotifier(member(Role.caissier));
      await world.put(debt());
      await open(tester);
      await openDebt(tester);
      for (final key in ['debt-edit', 'debt-close', 'debt-void']) {
        expect(k(key), findsNothing);
      }
    });

    testWidgets('classer (reste rappelé), puis rouvrir', (tester) async {
      await world.put(debt());
      await open(tester);
      await openDebt(tester);
      await tapKey(tester, 'debt-close');
      expect(saying('Il reste 80,00 \$'), findsOneWidget);
      await tapKey(tester, 'debt-close-yes');
      expect((await world.all('debts')).single['status'], 'closed');
      expect(k('debt-pay'), findsNothing);
      await tapKey(tester, 'debt-reopen');
      expect((await world.all('debts')).single['status'], 'open');
      expect(k('debt-pay'), findsOneWidget);
    });

    testWidgets('hors ligne, un changement en attente n\'est pas dit fait', (
      tester,
    ) async {
      await world.put(debt());
      await open(tester);
      await openDebt(tester);
      final gate = db.gate = Completer<void>();
      await tapKey(tester, 'debt-close');
      await tapKey(tester, 'debt-close-yes');
      expect(saying('pas encore confirmée par le serveur'), findsOneWidget);
      expect(enabled(tester, 'debt-close'), isFalse);
      expect(enabled(tester, 'debt-edit'), isFalse);
      gate.complete();
      await settle(tester);
      expect(saying('Dette classée.'), findsOneWidget);
    });

    testWidgets('annuler : confirmé ; refusé s\'il y a un remboursement', (
      tester,
    ) async {
      await world.put(debt());
      await world.putPaid('d1', repayment('o1', 1000));
      await open(tester);
      await openDebt(tester);
      await tapKey(tester, 'debt-void');
      await tapKey(tester, 'debt-void-yes');
      expect(saying('a déjà des remboursements'), findsOneWidget);
      expect((await world.all('debts')).single['status'], 'open');
      await world.putPaid(
        'd1',
        repayment('o1', 1000, status: OpStatus.deleted),
      );
      await settle(tester);
      await tapKey(tester, 'debt-void');
      expect(saying('définitive'), findsOneWidget);
      await tapKey(tester, 'debt-void-yes');
      expect((await world.all('debts')).single['status'], 'cancelled');
      for (final key in [
        'debt-edit',
        'debt-close',
        'debt-reopen',
        'debt-pay',
      ]) {
        expect(k(key), findsNothing);
      }
    });

    testWidgets('« Faire un reçu » : payeur et motif de la dette', (
      tester,
    ) async {
      await world.put(debt());
      await world.putPaid('d1', repayment('o1', 3000));
      await open(tester);
      await openDebt(tester);
      expect(find.text('Faire un reçu'), findsOneWidget);
      await tapKey(tester, 'debt-receipt-o1');
      expect(typed(tester, 'receipt-payer'), 'Jean Fictif');
      expect(
        typed(tester, 'receipt-purpose'),
        'Remboursement de dette : Avance sur salaire',
      );
      await tester.enterText(k('receipt-number'), '0001/DR-RTC-MALI/2026');
      await tapKey(tester, 'receipt-submit');
      await settle(tester);
      final r = (await db.collection('$root/receipts').get()).docs.single;
      expect(r['sourceId'], 'o1');
      expect(r['amountCents'], 3000);
      expect(find.text('Faire un reçu'), findsNothing);
      expect(saying('Reçu n° 0001'), findsWidgets);
      await tester.pumpAndSettle(const Duration(seconds: 4));
    });

    testWidgets('dette à payer : pas de reçu', (tester) async {
      await world.put(debt(side: DebtSide.payable));
      await world.putPaid('d1', repayment('o1', 3000, kind: OpKind.sortie));
      await open(tester);
      await tapKey(tester, 'debts-tab-payable');
      await openDebt(tester);
      expect(k('debt-payment-o1'), findsOneWidget);
      expect(find.text('Faire un reçu'), findsNothing);
    });
  });

  testWidgets('400 px, texte à 160 % : liste et fiche', (tester) async {
    me.value = member(Role.directeur);
    await world.putBook(
      book(
        'b2',
        'Un livre au nom vraiment très long pour '
            'une petite largeur',
      ),
    );
    final long = 'Une organisation non gouvernementale au nom très long ' * 2;
    await world.put(
      debt(
        party: long,
        amountCents: 99999999999,
        dueMs: day(2026, 12, 2),
        description: 'mot ' * 70,
      ),
    );
    await world.putPaid('d1', repayment('o1', 3000, by: long));
    await open(tester, size: const Size(400, 800), scale: 1.6);
    await expectUsable(tester, [
      'debts-tab-receivable',
      'debts-tab-payable',
      'debts-book',
      'debts-add',
      'debt-d1',
    ]);
    // Plus bas que l'écran : pas encore construit.
    await tester.scrollUntilVisible(
      k('debts-closed'),
      200,
      scrollable: find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await expectUsable(tester, ['debts-closed']);
    await tester.drag(find.byType(ListView), const Offset(0, 3000));
    await frames(tester);
    await openDebt(tester);
    await expectUsable(tester, [
      'debt-pay',
      'debt-edit',
      'debt-close',
      'debt-void',
      'debt-receipt-o1',
    ]);
  });
}
