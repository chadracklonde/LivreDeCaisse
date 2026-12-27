import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/operation.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/ui/budgets_page.dart';

import '../helpers/gated_firestore.dart';
import '../helpers/planning_screens.dart';
import '../helpers/receipt_screens.dart';

const _usd = 'budget-2026-12-fournitures-USD';

void main() {
  late GatedFirestore db;
  late PlanningWorld world;
  late ValueNotifier<Member> me;

  setUp(() async {
    db = GatedFirestore();
    world = PlanningWorld(db);
    me = ValueNotifier(member(Role.chargeFinances));
    await world.putBook(book('b1', 'Caisse'));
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
                  builder: (_, m, _) => BudgetsPage(
                    me: m,
                    workspaceId: ws,
                    cash: world.cash,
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

  Finder inCard(String text, [String card = _usd]) =>
      find.descendant(of: k(card), matching: saying(text));

  double? gauge(WidgetTester tester, [String card = _usd]) => tester
      .widget<LinearProgressIndicator>(
        find.descendant(
          of: k(card),
          matching: find.byType(LinearProgressIndicator),
        ),
      )
      .value;

  Future<void> pickCategory(WidgetTester tester, String label) async {
    await tapKey(tester, 'budget-category');
    await tester.tap(find.text(label).last);
    await settle(tester);
  }

  void press(WidgetTester tester, String key) =>
      tester.widget<ButtonStyleButton>(k(key)).onPressed!();

  group('jauge', () {
    testWidgets(
      'presque atteint, dépassé, tranquille : dits en toutes lettres',
      (tester) async {
        await world.putBudget(budget(categoryId: 'loyerLocaux'));
        await world.putBudget(budget());
        await world.putBudget(budget(categoryId: 'autre'));
        await world.putOp(spending('o1', 5000));
        await world.putOp(spending('o2', 3000));
        await world.putOp(spending('o3', 12000, categoryId: 'autre'));
        await open(tester);
        const over = 'budget-2026-12-autre-USD';
        const calm = 'budget-2026-12-loyerLocaux-USD';
        expect(inCard('80,00 \$ sur 100,00 \$ (80 %)'), findsOneWidget);
        expect(inCard('Bientôt épuisé'), findsOneWidget);
        expect(gauge(tester), 0.8);
        expect(inCard('120,00 \$ sur 100,00 \$ (120 %)', over), findsOneWidget);
        expect(inCard('Dépassé de 20,00 \$', over), findsOneWidget);
        expect(gauge(tester, over), 1);
        expect(inCard('0,00 \$ sur 100,00 \$ (0 %)', calm), findsOneWidget);
        expect(inCard('Reste 100,00 \$', calm), findsOneWidget);
        expect(inCard('Bola', calm), findsOneWidget);
        expect(saying('à confirmer'), findsNothing);
        // Une icône différente par état, pas seulement une couleur.
        final icons = {
          for (final c in [_usd, over, calm])
            tester
                .widget<Icon>(
                  find.descendant(of: k(c), matching: find.byType(Icon)).first,
                )
                .icon,
        };
        expect(icons, hasLength(3));
        double top(String key) => tester.getTopLeft(k(key)).dy;
        expect(top(over), lessThan(top(_usd)));
        expect(top(_usd), lessThan(top(calm)));
      },
    );

    testWidgets('une dépense qui arrive fait avancer la jauge', (tester) async {
      await world.putBudget(budget());
      await open(tester);
      expect(inCard('(0 %)'), findsOneWidget);
      await world.putOp(spending('o1', 10001));
      await settle(tester);
      expect(inCard('Dépassé de 0,01 \$'), findsOneWidget);
    });

    testWidgets('budgets lus sans opérations : « Calcul en attente »', (
      tester,
    ) async {
      await world.putBudget(budget());
      world.operations.cut.silent = true;
      await open(tester);
      expect(inCard('Calcul en attente'), findsOneWidget);
      expect(inCard('100,00 \$'), findsOneWidget);
      expect(saying('%'), findsNothing);
      expect(find.byType(LinearProgressIndicator), findsNothing);
    });

    testWidgets('cache sans dépense connue : pas 0 % ; avec, à confirmer', (
      tester,
    ) async {
      await world.putBudget(budget());
      world.operations.cut.offline = true;
      await open(tester);
      expect(inCard('Calcul en attente'), findsOneWidget);
      expect(saying('%'), findsNothing);
      await world.putOp(spending('o1', 12000));
      await settle(tester);
      expect(inCard('(120 %) — à confirmer'), findsOneWidget);
      expect(inCard('Dépassé de 20,00 \$ — à confirmer'), findsOneWidget);
    });

    testWidgets('budget non confirmé, ou opération illisible : à confirmer', (
      tester,
    ) async {
      await world.putBudget(budget());
      await world.putOp(spending('o1', 5000));
      world.planning.cut.offline = true;
      await open(tester);
      expect(inCard('(50 %) — à confirmer'), findsOneWidget);
      world.planning.cut.offline = false;
      world.operations.cut.skipped = 1;
      await open(tester);
      expect(inCard('(50 %) — à confirmer'), findsOneWidget);
      expect(saying('1 opération illisible'), findsOneWidget);
    });

    testWidgets('dépense encore en cours d’envoi : à confirmer', (
      tester,
    ) async {
      await world.putBudget(budget());
      await world.putOp(spending('o1', 5000));
      world.operations.cut.sending = true;
      await open(tester);
      expect(inCard('(50 %) — à confirmer'), findsOneWidget);
      expect(saying('Hors ligne'), findsNothing);
      world.operations.cut.sending = false;
      await world.putOp(spending('o2', 1000));
      await settle(tester);
      expect(inCard('(60 %)'), findsOneWidget);
      expect(saying('à confirmer'), findsNothing);
    });

    testWidgets('lecture des opérations coupée : ancien consommé retiré', (
      tester,
    ) async {
      await world.putBudget(budget());
      await world.putOp(spending('o1', 8000));
      await open(tester);
      expect(inCard('(80 %)'), findsOneWidget);
      world.operations.cut.fail();
      await settle(tester);
      expect(saying('%'), findsNothing);
      expect(saying('80,00'), findsNothing);
      expect(inCard('Dépenses non lues'), findsOneWidget);
      await tapKey(tester, 'budgets-operations-retry');
      expect(inCard('(80 %)'), findsOneWidget);
    });
  });

  group('liste', () {
    testWidgets('vide confirmé, puis non confirmé : « aucun » et inconnu', (
      tester,
    ) async {
      await open(tester);
      expect(saying('Aucun budget en décembre 2026'), findsOneWidget);
      world.planning.cut.offline = true;
      await open(tester);
      expect(saying('Aucun budget'), findsNothing);
      expect(k('budgets-not-received'), findsOneWidget);
    });

    testWidgets('budget illisible : dit, et pas « aucun »', (tester) async {
      world.planning.cut.skipped = 1;
      await open(tester);
      expect(saying('Aucun budget'), findsNothing);
      expect(saying('1 budget illisible'), findsOneWidget);
    });

    testWidgets('liste coupée : retirée, à réessayer', (tester) async {
      await world.putBudget(budget());
      await open(tester);
      world.planning.cut.fail();
      await settle(tester);
      expect(k(_usd), findsNothing);
      expect(saying('Aucun budget'), findsNothing);
      await tapKey(tester, 'budgets-retry');
      expect(k(_usd), findsOneWidget);
    });

    testWidgets('mois suivant et précédent : budgets et dépenses du mois', (
      tester,
    ) async {
      await world.putBudget(budget());
      await world.putBudget(budget(month: 11, amountCents: 5000));
      await world.putOp(spending('o1', 1000));
      await world.putOp(spending('o2', 5000, month: 11));
      await open(tester);
      expect(saying('Décembre 2026'), findsOneWidget);
      await tapKey(tester, 'budgets-month-prev');
      expect(saying('Novembre 2026'), findsOneWidget);
      expect(k(_usd), findsNothing);
      expect(
        inCard('50,00 \$ sur 50,00 \$', 'budget-2026-11-fournitures-USD'),
        findsOneWidget,
      );
      await tapKey(tester, 'budgets-month-next');
      await tapKey(tester, 'budgets-month-next');
      // On prépare le mois prochain.
      expect(saying('Janvier 2027'), findsOneWidget);
      expect(k('budgets-add'), findsOneWidget);
      expect(world.operations.asked, [
        ('b1', 2026, 12),
        ('b1', 2026, 11),
        ('b1', 2026, 12),
        ('b1', 2027, 1),
      ]);
    });

    testWidgets('plusieurs livres : on choisit', (tester) async {
      me.value = member(Role.chargeFinances, books: const ['b1', 'b2']);
      await world.putBook(book('b2', 'Studio'));
      await world.putBudget(budget());
      await open(tester);
      expect(k(_usd), findsOneWidget);
      await tapKey(tester, 'budgets-book');
      await tester.tap(find.text('Studio').last);
      await settle(tester);
      expect(k(_usd), findsNothing);
      expect(saying('Aucun budget'), findsOneWidget);
    });

    testWidgets('livre archivé : lecture seule', (tester) async {
      await world.putBook(book('b1', 'Caisse', archived: true));
      await world.putBudget(budget());
      await open(tester);
      expect(inCard('(0 %)'), findsOneWidget);
      expect(saying('lecture seule'), findsOneWidget);
      expect(k('budgets-add'), findsNothing);
      expect(k('budgets-copy'), findsNothing);
      await tapKey(tester, _usd);
      expect(k('budget-save'), findsNothing);
    });

    for (final (name, lost) in [
      ('dernier livre retiré', member(Role.chargeFinances, books: const [])),
      ('rôle changé', member(Role.caissier)),
    ]) {
      testWidgets('$name : page et formulaire fermés', (tester) async {
        await world.putBudget(budget());
        await open(tester);
        await tapKey(tester, _usd);
        expect(k('budget-save'), findsOneWidget);
        me.value = lost;
        await settle(tester);
        await tester.pumpAndSettle();
        expect(find.byType(BudgetsPage), findsNothing);
        expect(k('budget-save'), findsNothing);
        expect(saying('100,00'), findsNothing);
        expect(find.text('ouvrir'), findsOneWidget);
      });
    }

    testWidgets('caissier : la page ne s’ouvre pas', (tester) async {
      me.value = member(Role.caissier);
      await world.putBudget(budget());
      await open(tester);
      await tester.pumpAndSettle();
      expect(find.byType(BudgetsPage), findsNothing);
      expect(world.operations.asked, isEmpty);
    });
  });

  group('saisie', () {
    testWidgets(
      'nouveau budget : enregistré pour le livre et le mois affichés',
      (tester) async {
        await open(tester);
        await tapKey(tester, 'budgets-month-next');
        await tapKey(tester, 'budgets-add');
        await tapKey(tester, 'budget-save');
        expect(saying('Choisissez une catégorie'), findsOneWidget);
        await pickCategory(tester, 'Fournitures');
        await tapKey(tester, 'budget-currency-usd');
        await tester.enterText(k('budget-amount'), '120,50');
        await tapKey(tester, 'budget-save');
        expect(k('budget-save'), findsNothing);
        final saved = (await world.budgets())['2027-01-fournitures-USD']!;
        expect(saved['amountCents'], 12050);
        expect(saved['updatedByName'], 'Awa');
        expect(k('budget-2027-01-fournitures-USD'), findsOneWidget);
      },
    );

    testWidgets('déjà fixé : on le corrige, on ne l’écrase pas', (
      tester,
    ) async {
      await world.putBudget(budget());
      await open(tester);
      await tapKey(tester, 'budgets-add');
      await pickCategory(tester, 'Fournitures');
      await tapKey(tester, 'budget-currency-usd');
      await tester.enterText(k('budget-amount'), '5');
      await tapKey(tester, 'budget-save');
      expect(saying('existe déjà'), findsOneWidget);
      expect(world.planning.saves, 0);
      // L'autre devise est libre.
      await tapKey(tester, 'budget-currency-cdf');
      await tapKey(tester, 'budget-save');
      expect(world.planning.saves, 1);
    });

    testWidgets('liste non confirmée : le remplacement possible est annoncé', (
      tester,
    ) async {
      world.planning.cut.offline = true;
      await open(tester);
      await tapKey(tester, 'budgets-add');
      expect(saying('il sera remplacé'), findsOneWidget);
    });

    testWidgets('corriger : le montant seul', (tester) async {
      await world.putBudget(budget());
      await open(tester);
      await tapKey(tester, _usd);
      expect(k('budget-category'), findsNothing);
      expect(typedAmount(tester), '100');
      await tester.enterText(k('budget-amount'), '200');
      await tapKey(tester, 'budget-save');
      expect((await world.budgets()).values.single['amountCents'], 20000);
      expect(inCard('sur 200,00 \$'), findsOneWidget);
    });

    testWidgets('supprimer demande d’abord', (tester) async {
      await world.putBudget(budget());
      await open(tester);
      await tapKey(tester, _usd);
      await tapKey(tester, 'budget-delete');
      await tapKey(tester, 'budget-delete-no');
      expect(await world.budgets(), hasLength(1));
      await tapKey(tester, 'budget-delete');
      await tapKey(tester, 'budget-delete-yes');
      await tester.pumpAndSettle();
      expect(await world.budgets(), isEmpty);
      expect(k('budget-save'), findsNothing);
      expect(find.byType(BudgetsPage), findsOneWidget);
    });

    testWidgets('hors ligne : fermé dès la remise ; double appui, un envoi', (
      tester,
    ) async {
      db.gate = Completer<void>();
      await world.putBudget(budget());
      await open(tester);
      await tapKey(tester, _usd);
      await tester.enterText(k('budget-amount'), '200');
      final save = tester
          .widget<ButtonStyleButton>(k('budget-save'))
          .onPressed!;
      save();
      save();
      await settle(tester);
      await tester.pump(const Duration(seconds: 1));
      await settle(tester);
      expect(k('budget-save'), findsNothing);
      expect(find.byType(BudgetsPage), findsOneWidget);
      expect(world.planning.saves, 1);
      expect(saying('en attente d\'envoi'), findsOneWidget);
      // Refusé bien après : c'est dit.
      db.gate!.completeError(
        FirebaseException(plugin: 'f', code: 'permission-denied'),
      );
      await settle(tester);
      await tester.pumpAndSettle();
      expect(saying('le livre a été archivé'), findsOneWidget);
    });

    for (final (name, change) in [
      ('livre retiré', 'lost'),
      ('livre archivé', 'archived'),
    ]) {
      testWidgets('$name pendant la saisie : formulaire fermé, et dit', (
        tester,
      ) async {
        me.value = member(Role.chargeFinances, books: const ['b1', 'b2']);
        await world.putBook(book('b2', 'Studio'));
        await world.putBudget(budget());
        await open(tester);
        await tapKey(tester, _usd);
        if (change == 'lost') {
          me.value = member(Role.chargeFinances, books: const ['b2']);
        } else {
          await world.putBook(book('b1', 'Caisse', archived: true));
        }
        await settle(tester);
        await tester.pumpAndSettle();
        expect(k('budget-save'), findsNothing);
        expect(find.byType(BudgetsPage), findsOneWidget);
        expect(saying('Formulaire fermé'), findsOneWidget);
        expect(k(_usd), change == 'lost' ? findsNothing : findsOneWidget);
      });
    }

    testWidgets('double appui sur « Nouveau budget » : un formulaire', (
      tester,
    ) async {
      await open(tester);
      final add = tester.widget<ButtonStyleButton>(k('budgets-add')).onPressed!;
      add();
      add();
      await settle(tester);
      expect(k('budget-save'), findsOneWidget);
    });
  });

  group('reprendre le mois précédent', () {
    testWidgets('copie, dit combien ; double appui, une copie', (tester) async {
      await world.putBudget(budget(month: 11));
      await world.putBudget(budget(month: 11, currency: Currency.cdf));
      await open(tester);
      final hold = world.planning.holdingCopy = Completer<void>();
      final copy = tester
          .widget<ButtonStyleButton>(k('budgets-copy'))
          .onPressed!;
      copy();
      copy();
      await settle(tester);
      expect(world.planning.copies, 1);
      expect(enabled(tester, 'budgets-copy'), isFalse);
      hold.complete();
      await settle(tester);
      expect(saying('2 budgets repris de novembre 2026'), findsOneWidget);
      expect(k(_usd), findsOneWidget);
      expect(enabled(tester, 'budgets-copy'), isTrue);
    });

    testWidgets('mois précédent illisible : pas dit sans budget', (
      tester,
    ) async {
      await db.doc('$root/books/b1/budgets/x').set({'year': 2026, 'month': 11});
      await open(tester);
      press(tester, 'budgets-copy');
      await settle(tester);
      expect(saying('Rien à reprendre'), findsNothing);
      expect(saying('1 budget illisible en novembre 2026'), findsOneWidget);
    });

    testWidgets('rien à reprendre : dit', (tester) async {
      await open(tester);
      press(tester, 'budgets-copy');
      await settle(tester);
      expect(saying('Rien à reprendre'), findsOneWidget);
    });
  });

  testWidgets('400 px, texte à 1,6 : page et formulaire utilisables', (
    tester,
  ) async {
    me.value = member(Role.chargeFinances, books: const ['b1', 'b2']);
    await world.putBook(
      book('b2', 'Caisse de la rédaction et des correspondants'),
    );
    await world.putBudget(
      budget(
        categoryId: 'transportLogistique',
        currency: Currency.cdf,
        amountCents: maxAmountCents,
      ),
    );
    await world.putBudget(budget());
    await world.putOp(spending('o1', 99999999));
    await open(tester, size: const Size(400, 800), scale: 1.6);
    await expectUsable(tester, [
      'budgets-book',
      'budgets-month-prev',
      'budgets-month-next',
      'budgets-add',
      'budgets-copy',
      _usd,
    ]);
    await tapKey(tester, _usd);
    await expectUsable(tester, [
      'budget-amount',
      'budget-delete',
      'budget-form-cancel',
      'budget-save',
    ]);
    await tapKey(tester, 'budget-form-cancel');
    // La liste ne garde pas ce qui est hors de l'écran.
    await tester.drag(find.byType(ListView), const Offset(0, 2000));
    await frames(tester);
    await tapKey(tester, 'budgets-add');
    await expectUsable(tester, [
      'budget-category',
      'budget-currency-usd',
      'budget-currency-cdf',
      'budget-amount',
      'budget-save',
    ]);
  });

  testWidgets('transferts et changes ne consomment rien', (tester) async {
    await world.putBudget(budget());
    await world.putOp(spending('o1', 5000, transferId: 't1'));
    await world.putOp(spending('o2', 5000, kind: OpKind.change));
    await open(tester);
    expect(inCard('(0 %)'), findsOneWidget);
  });
}

String typedAmount(WidgetTester tester) => tester
    .widget<EditableText>(
      find.descendant(
        of: k('budget-amount'),
        matching: find.byType(EditableText),
      ),
    )
    .controller
    .text;
