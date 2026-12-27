import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:livre_de_caisse/domain/book.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/ui/goals_page.dart';

import '../helpers/gated_firestore.dart';
import '../helpers/planning_screens.dart';
import '../helpers/receipt_screens.dart' hide book;

Book book(
  String id,
  String name, {
  int usd = 100000,
  int cdf = 0,
  bool archived = false,
}) => Book(
  id: id,
  name: name,
  type: BookType.caisseEspeces,
  color: 1,
  archived: archived,
  // toCreateMap : le solde vaut l'ouverture.
  openingUsdCents: usd,
  openingCdfCents: cdf,
  balanceUsdCents: usd,
  balanceCdfCents: cdf,
  createdAt: DateTime.utc(2026),
);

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
    DateTime? picked,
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
                  builder: (_, m, _) => GoalsPage(
                    me: m,
                    workspaceId: ws,
                    cash: world.cash,
                    now: () => receiptNow,
                    pickDate: (_, {required initial, required help}) async =>
                        picked,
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

  Finder within(String key, String text) =>
      find.descendant(of: k(key), matching: saying(text));

  /// Objectif de 500,00 $, dont [saved] mis de côté.
  Future<void> seed([int saved = 30000]) async {
    await world.putGoal(goal());
    if (saved != 0) await world.putMove(goalMove('m1', saved));
  }

  Future<void> type(WidgetTester tester, String text) =>
      tester.enterText(k('goal-move-amount'), text);

  group('état', () {
    testWidgets('mis de côté, disponible, reste, et la phrase permanente', (
      tester,
    ) async {
      await seed();
      await open(tester);
      expect(
        find.text('Mettre de côté ne sort pas l\'argent de la caisse.'),
        findsOneWidget,
      );
      expect(within('goals-usd', 'Solde : 1 000,00 \$'), findsOneWidget);
      expect(within('goals-usd', 'Mis de côté : 300,00 \$'), findsOneWidget);
      expect(within('goals-usd', 'Disponible : 700,00 \$'), findsOneWidget);
      expect(within('goals-cdf', 'Disponible : 0 FC'), findsOneWidget);
      expect(
        within('goal-g1', '300,00 \$ sur 500,00 \$ (60 %)'),
        findsOneWidget,
      );
      expect(within('goal-g1', 'Reste 200,00 \$'), findsOneWidget);
      expect(saying('à confirmer'), findsNothing);
    });

    testWidgets('sans objectif : la phrase reste, et « aucun » est sûr', (
      tester,
    ) async {
      await open(tester);
      expect(saying('ne sort pas l\'argent'), findsOneWidget);
      expect(saying('Aucun objectif'), findsOneWidget);
      expect(within('goals-usd', 'Mis de côté : 0,00 \$'), findsOneWidget);
    });

    testWidgets('cible dépassée : atteinte, pourcentage réel', (tester) async {
      await seed(60000);
      await open(tester);
      expect(within('goal-g1', '(120 %)'), findsOneWidget);
      expect(within('goal-g1', 'Cible atteinte'), findsOneWidget);
    });

    testWidgets('échéance passée : dite si la cible n’est pas atteinte', (
      tester,
    ) async {
      final due = DateTime.utc(2026, 12, 21).millisecondsSinceEpoch;
      await world.putGoal(goal(dueMs: due));
      await open(tester);
      expect(within('goal-g1', '21/12/2026'), findsOneWidget);
      expect(within('goal-g1', 'dépassée'), findsOneWidget);
    });

    testWidgets('plus mis de côté que le solde : négatif, en rouge, et dit', (
      tester,
    ) async {
      await world.putBook(book('b1', 'Caisse', usd: 10000));
      await seed(15000);
      await open(tester);
      final line = within('goals-usd', 'Disponible : -50,00 \$');
      expect(line, findsOneWidget);
      final theme = Theme.of(tester.element(line));
      expect(tester.widget<Text>(line).style!.color, theme.colorScheme.error);
      expect(within('goals-usd', 'plus que le solde'), findsOneWidget);
    });

    testWidgets('archivé : à part, et son montant redevient disponible', (
      tester,
    ) async {
      await seed();
      await world.putGoal(goal(id: 'g2', name: 'Studio', archived: true));
      await world.putMove(goalMove('m2', 5000, goalId: 'g2'));
      await open(tester);
      expect(saying('Objectifs archivés'), findsOneWidget);
      expect(within('goals-usd', 'Disponible : 700,00 \$'), findsOneWidget);
      expect(k('goal-deposit-g2'), findsNothing);
      expect(k('goal-reopen-g2'), findsOneWidget);
    });
  });

  group('pas confirmé', () {
    testWidgets('mouvements pas arrivés : « Montant à confirmer », pas 0 %', (
      tester,
    ) async {
      await seed();
      world.planning.movesMissing = true;
      await open(tester);
      expect(within('goal-g1', 'Montant à confirmer'), findsOneWidget);
      expect(saying('%'), findsNothing);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(within('goals-usd', 'Mis de côté : à confirmer'), findsOneWidget);
      expect(within('goals-usd', 'Disponible : à confirmer'), findsOneWidget);
    });

    testWidgets('hors ligne : chiffres connus, tous à confirmer', (
      tester,
    ) async {
      await seed();
      world.planning.goalsCut.offline = true;
      await open(tester);
      expect(
        within('goal-g1', 'Montant à confirmer : 300,00 \$ sur 500,00 \$'),
        findsOneWidget,
      );
      expect(
        within('goals-usd', 'Disponible : 700,00 \$ — à confirmer'),
        findsOneWidget,
      );
      expect(within('goals-usd', 'Solde : 1 000,00 \$'), findsOneWidget);
    });

    for (final (name, set) in <(String, void Function(PlanningWorld))>[
      ('du cache', (w) => w.books.cut.offline = true),
      ('en cours d’envoi', (w) => w.books.cut.sending = true),
    ]) {
      testWidgets('solde $name : disponible à confirmer', (tester) async {
        await seed();
        set(world);
        await open(tester);
        expect(
          within('goals-usd', 'Solde : 1 000,00 \$ — à confirmer'),
          findsOneWidget,
        );
        expect(
          within('goals-usd', 'Disponible : 700,00 \$ — à confirmer'),
          findsOneWidget,
        );
        final aside = tester.widget<Text>(within('goals-usd', 'Mis de côté'));
        expect(plain(aside.data!), 'Mis de côté : 300,00 \$');
      });
    }

    testWidgets('objectif illisible : dit, et rien n’est sûr', (tester) async {
      world.planning.goalsCut.skipped = 1;
      await open(tester);
      expect(saying('Aucun objectif'), findsNothing);
      expect(saying('1 objectif illisible'), findsOneWidget);
      expect(within('goals-usd', 'Disponible : à confirmer'), findsOneWidget);
    });

    testWidgets('liste vide du cache : pas « aucun »', (tester) async {
      world.planning.goalsCut.offline = true;
      await open(tester);
      expect(saying('Aucun objectif'), findsNothing);
      expect(k('goals-not-received'), findsOneWidget);
    });

    testWidgets('objectifs coupés : retirés, à réessayer', (tester) async {
      await seed();
      await open(tester);
      world.planning.goalsCut.fail();
      await settle(tester);
      expect(k('goal-g1'), findsNothing);
      expect(saying('300,00'), findsNothing);
      expect(saying('700,00'), findsNothing);
      await tapKey(tester, 'goals-retry');
      expect(within('goal-g1', '(60 %)'), findsOneWidget);
    });

    testWidgets('livre illisible : pas « aucun livre », et à réessayer', (
      tester,
    ) async {
      world.bookReads.refuse('$root/books/b1');
      await open(tester);
      expect(saying('Aucun livre'), findsNothing);
      expect(saying('Impossible de charger les livres'), findsOneWidget);
      world.bookReads.allow('$root/books/b1');
      await tapKey(tester, 'goals-books-retry');
      await settle(tester);
      expect(saying('Livre : Caisse'), findsOneWidget);
    });

    testWidgets('livres coupés : ancien solde retiré, même en réessayant', (
      tester,
    ) async {
      await seed();
      await open(tester);
      world.books.cut.fail();
      await settle(tester);
      expect(saying('1 000,00'), findsNothing);
      expect(saying('700,00'), findsNothing);
      expect(within('goal-g1', '300,00 \$'), findsOneWidget);
      world.books.cut.silent = true;
      await tapKey(tester, 'goals-books-retry');
      expect(saying('1 000,00'), findsNothing);
    });
  });

  group('apports et retraits', () {
    testWidgets('mettre de côté : enregistré, chiffres à jour', (tester) async {
      await seed();
      await open(tester);
      await tapKey(tester, 'goal-deposit-g1');
      await type(tester, '50,50');
      await tapKey(tester, 'goal-move-save');
      expect(k('goal-move-save'), findsNothing);
      expect(
        (await world.docs('goalMoves')).map((m) => m['amountCents']),
        contains(5050),
      );
      expect(within('goals-usd', 'Disponible : 649,50 \$'), findsOneWidget);
      // La caisse n'a pas bougé.
      expect(within('goals-usd', 'Solde : 1 000,00 \$'), findsOneWidget);
    });

    testWidgets('retirer : au plus ce qui est mis de côté', (tester) async {
      await seed();
      await open(tester);
      await tapKey(tester, 'goal-withdraw-g1');
      await type(tester, '300,01');
      await tapKey(tester, 'goal-move-save');
      expect(saying('300,00 \$ mis de côté'), findsOneWidget);
      expect(world.planning.goalMoves, 0);
      await type(tester, '300');
      await tapKey(tester, 'goal-move-save');
      expect(k('goal-move-save'), findsNothing);
      expect(within('goal-g1', '(0 %)'), findsOneWidget);
      expect(enabled(tester, 'goal-withdraw-g1'), isFalse);
    });

    testWidgets('retrait sans montant connu : refusé, et dit pourquoi', (
      tester,
    ) async {
      await seed();
      world.planning.movesMissing = true;
      await open(tester);
      await tapKey(tester, 'goal-withdraw-g1');
      await type(tester, '1');
      await tapKey(tester, 'goal-move-save');
      expect(saying('pas encore reçu'), findsOneWidget);
      expect(world.planning.goalMoves, 0);
    });

    testWidgets('disponible négatif : demande d’abord', (tester) async {
      await world.putBook(book('b1', 'Caisse', usd: 40000));
      await seed();
      await open(tester);
      await tapKey(tester, 'goal-deposit-g1');
      await type(tester, '100');
      await tapKey(tester, 'goal-move-save');
      // Tout juste zéro : aucune question.
      expect(world.planning.goalMoves, 1);
      await tapKey(tester, 'goal-deposit-g1');
      await type(tester, '0,01');
      await tapKey(tester, 'goal-move-save');
      expect(saying('-0,01 \$'), findsOneWidget);
      await tapKey(tester, 'goal-negative-no');
      expect(world.planning.goalMoves, 1);
      expect(k('goal-move-save'), findsOneWidget);
      await tapKey(tester, 'goal-move-save');
      await tapKey(tester, 'goal-negative-yes');
      expect(world.planning.goalMoves, 2);
      expect(within('goals-usd', 'Disponible : -0,01 \$'), findsOneWidget);
    });

    testWidgets('hors ligne, aucun apport connu : plus que le solde, demandé', (
      tester,
    ) async {
      await seed();
      world.planning.movesMissing = true;
      world.planning.goalsCut.offline = true;
      await open(tester);
      await tapKey(tester, 'goal-deposit-g1');
      await type(tester, '1000,01');
      await tapKey(tester, 'goal-move-save');
      expect(saying('-0,01 \$ — à confirmer'), findsOneWidget);
      await tapKey(tester, 'goal-negative-no');
      expect(world.planning.goalMoves, 0);
      await tapKey(tester, 'goal-move-save');
      await tapKey(tester, 'goal-negative-yes');
      expect(world.planning.goalMoves, 1);
    });

    testWidgets('objectifs coupés pendant la saisie : apport refusé', (
      tester,
    ) async {
      await seed();
      await open(tester);
      await tapKey(tester, 'goal-deposit-g1');
      await type(tester, '1');
      world.planning.goalsCut.fail();
      await settle(tester);
      await tapKey(tester, 'goal-move-save');
      expect(saying('n\'est plus lu'), findsOneWidget);
      expect(world.planning.goalMoves, 0);
    });

    testWidgets('lecture coupée pendant la saisie : plus d’ancien chiffre', (
      tester,
    ) async {
      await seed();
      await open(tester);
      await tapKey(tester, 'goal-withdraw-g1');
      expect(saying('300,00'), findsWidgets);
      world.planning.goalsCut.fail();
      await settle(tester);
      expect(saying('300,00'), findsNothing);
      await type(tester, '1');
      await tapKey(tester, 'goal-move-save');
      expect(world.planning.goalMoves, 0);
    });

    testWidgets('archivé par un collègue pendant la saisie : refusé', (
      tester,
    ) async {
      await seed();
      await open(tester);
      await tapKey(tester, 'goal-deposit-g1');
      await world.putGoal(goal(archived: true));
      await settle(tester);
      await type(tester, '1');
      await tapKey(tester, 'goal-move-save');
      expect(saying('vient d\'être archivé'), findsOneWidget);
      expect(world.planning.goalMoves, 0);
    });

    testWidgets('hors ligne : fermé dès la remise ; double appui, un envoi', (
      tester,
    ) async {
      await seed();
      await open(tester);
      db.gate = Completer<void>();
      await tapKey(tester, 'goal-deposit-g1');
      await type(tester, '5');
      final save = tester
          .widget<ButtonStyleButton>(k('goal-move-save'))
          .onPressed!;
      save();
      save();
      await settle(tester);
      await tester.pump(const Duration(seconds: 1));
      await settle(tester);
      expect(k('goal-move-save'), findsNothing);
      expect(world.planning.goalMoves, 1);
      expect(saying('en attente d\'envoi'), findsOneWidget);
      db.gate!.completeError(
        FirebaseException(plugin: 'f', code: 'permission-denied'),
      );
      await settle(tester);
      await tester.pumpAndSettle();
      expect(saying('le livre ou l\'objectif a été archivé'), findsOneWidget);
    });
  });

  group('objectif', () {
    testWidgets('nouveau : nom et cible exigés, puis enregistré', (
      tester,
    ) async {
      await open(tester, picked: DateTime(2027, 3, 1, 15));
      await tapKey(tester, 'goals-add');
      await tapKey(tester, 'goal-save');
      expect(saying('Donnez un nom'), findsOneWidget);
      await tester.enterText(k('goal-name'), 'Groupe électrogène');
      await tapKey(tester, 'goal-currency-usd');
      await tester.enterText(k('goal-target'), '1200');
      await tapKey(tester, 'goal-due');
      expect(saying('01/03/2027'), findsOneWidget);
      await tapKey(tester, 'goal-save');
      expect(k('goal-save'), findsNothing);
      final saved = (await world.docs('goals')).single;
      expect(saved['name'], 'Groupe électrogène');
      expect(saved['targetCents'], 120000);
      expect(saved['currency'], 'USD');
      expect(saved['dueMs'], DateTime.utc(2027, 3, 1).millisecondsSinceEpoch);
      expect(saved['archived'], isFalse);
      expect(saying('Groupe électrogène'), findsWidgets);
    });

    testWidgets('corriger : la devise ne change pas', (tester) async {
      await seed();
      await open(tester);
      await tapKey(tester, 'goal-edit-g1');
      expect(k('goal-currency-usd'), findsNothing);
      await tester.enterText(k('goal-target'), '600');
      await tapKey(tester, 'goal-save');
      expect((await world.docs('goals')).single['targetCents'], 60000);
      expect(within('goal-g1', '(50 %)'), findsOneWidget);
    });

    testWidgets('archiver demande d’abord, puis rouvrir', (tester) async {
      await seed();
      await open(tester);
      await tapKey(tester, 'goal-edit-g1');
      await tapKey(tester, 'goal-archive');
      expect(saying('300,00 \$ redeviennent disponibles'), findsOneWidget);
      await tapKey(tester, 'goal-archive-no');
      expect(world.planning.goalSaves, 0);
      await tapKey(tester, 'goal-archive');
      await tapKey(tester, 'goal-archive-yes');
      await tester.pumpAndSettle();
      expect(k('goal-save'), findsNothing);
      expect(within('goals-usd', 'Disponible : 1 000,00 \$'), findsOneWidget);
      await tapKey(tester, 'goal-reopen-g1');
      expect((await world.docs('goals')).single['archived'], isFalse);
      expect(within('goals-usd', 'Disponible : 700,00 \$'), findsOneWidget);
    });

    testWidgets('rouvrir au-delà du disponible : demande d’abord', (
      tester,
    ) async {
      await world.putBook(book('b1', 'Caisse', usd: 10000));
      await world.putGoal(goal(archived: true));
      await world.putMove(goalMove('m1', 15000));
      await open(tester);
      await tapKey(tester, 'goal-reopen-g1');
      expect(saying('-50,00 \$'), findsOneWidget);
      await tapKey(tester, 'goal-negative-no');
      expect(world.planning.goalSaves, 0);
      await tapKey(tester, 'goal-reopen-g1');
      await tapKey(tester, 'goal-negative-yes');
      expect(world.planning.goalSaves, 1);
    });

    testWidgets('rouvrir sans montant connu : demande d’abord', (tester) async {
      await world.putGoal(goal(archived: true));
      await world.putMove(goalMove('m1', 15000));
      world.planning.movesMissing = true;
      world.planning.goalsCut.offline = true;
      await open(tester);
      await tapKey(tester, 'goal-reopen-g1');
      expect(saying('n\'est pas encore connu'), findsOneWidget);
      expect(saying('1 000,00 \$ — à confirmer'), findsWidgets);
      await tapKey(tester, 'goal-negative-no');
      expect(world.planning.goalSaves, 0);
      await tapKey(tester, 'goal-reopen-g1');
      await tapKey(tester, 'goal-negative-yes');
      expect(world.planning.goalSaves, 1);
    });

    testWidgets('changé par un collègue : seul le champ touché est écrit', (
      tester,
    ) async {
      await seed();
      await open(tester);
      await tapKey(tester, 'goal-edit-g1');
      await world.putGoal(goal(targetCents: 70000));
      await settle(tester);
      await tester.enterText(k('goal-name'), 'Studio');
      await tapKey(tester, 'goal-save');
      final saved = (await world.docs('goals')).single;
      expect((saved['name'], saved['targetCents']), ('Studio', 70000));
    });

    testWidgets('archiver avec une saisie en cours : la perte est dite', (
      tester,
    ) async {
      await seed();
      await open(tester);
      await tapKey(tester, 'goal-edit-g1');
      await tapKey(tester, 'goal-archive');
      expect(saying('ne seront pas enregistrés'), findsNothing);
      await tapKey(tester, 'goal-archive-no');
      await tester.enterText(k('goal-target'), '600');
      await tapKey(tester, 'goal-archive');
      expect(saying('ne seront pas enregistrés'), findsOneWidget);
      await tapKey(tester, 'goal-archive-no');
      expect(world.planning.goalSaves, 0);
    });

    testWidgets('objectifs coupés pendant la correction : rien n’est écrit', (
      tester,
    ) async {
      await seed();
      await open(tester);
      await tapKey(tester, 'goal-edit-g1');
      await tester.enterText(k('goal-target'), '600');
      world.planning.goalsCut.fail();
      await settle(tester);
      await tapKey(tester, 'goal-save');
      expect(saying('n\'est plus lu'), findsOneWidget);
      await tapKey(tester, 'goal-archive');
      expect(k('goal-archive-yes'), findsNothing);
      expect(world.planning.goalSaves, 0);
    });

    testWidgets('archivé entre-temps : la correction ne le rouvre pas', (
      tester,
    ) async {
      await seed();
      await open(tester);
      await tapKey(tester, 'goal-edit-g1');
      await world.putGoal(goal(archived: true));
      await settle(tester);
      await tester.enterText(k('goal-target'), '600');
      await tapKey(tester, 'goal-save');
      expect(world.planning.goalSaves, 0);
      expect(saying('vient d\'être archivé'), findsOneWidget);
    });

    testWidgets('double appui sur « Nouvel objectif » : un formulaire', (
      tester,
    ) async {
      await open(tester);
      final add = tester.widget<ButtonStyleButton>(k('goals-add')).onPressed!;
      add();
      add();
      await settle(tester);
      expect(k('goal-save'), findsOneWidget);
    });
  });

  group('accès', () {
    testWidgets('plusieurs livres : on choisit', (tester) async {
      me.value = member(Role.chargeFinances, books: const ['b1', 'b2']);
      await world.putBook(book('b2', 'Studio', usd: 700));
      await seed();
      await open(tester);
      await tapKey(tester, 'goals-book');
      await tester.tap(find.text('Studio').last);
      await settle(tester);
      expect(k('goal-g1'), findsNothing);
      expect(within('goals-usd', 'Disponible : 7,00 \$'), findsOneWidget);
    });

    testWidgets('livre archivé : lecture seule', (tester) async {
      await world.putBook(book('b1', 'Caisse', archived: true));
      await seed();
      await world.putGoal(goal(id: 'g2', archived: true));
      await open(tester);
      expect(within('goal-g1', '(60 %)'), findsOneWidget);
      expect(saying('lecture seule'), findsOneWidget);
      for (final key in [
        'goals-add',
        'goal-deposit-g1',
        'goal-withdraw-g1',
        'goal-edit-g1',
        'goal-reopen-g2',
      ]) {
        expect(k(key), findsNothing, reason: key);
      }
    });

    for (final (name, lost) in [
      ('dernier livre retiré', member(Role.chargeFinances, books: const [])),
      ('rôle changé', member(Role.caissier)),
    ]) {
      testWidgets('$name : page et formulaire fermés', (tester) async {
        await seed();
        await open(tester);
        await tapKey(tester, 'goal-deposit-g1');
        me.value = lost;
        await settle(tester);
        await tester.pumpAndSettle();
        expect(find.byType(GoalsPage), findsNothing);
        expect(k('goal-move-save'), findsNothing);
        expect(saying('300,00'), findsNothing);
        expect(find.text('ouvrir'), findsOneWidget);
      });
    }

    testWidgets('caissier : la page ne s’ouvre pas', (tester) async {
      me.value = member(Role.caissier);
      await seed();
      await open(tester);
      await tester.pumpAndSettle();
      expect(find.byType(GoalsPage), findsNothing);
    });

    for (final lost in [true, false]) {
      testWidgets(
        'livre ${lost ? 'retiré' : 'archivé'} pendant la saisie : formulaire '
        'fermé, et dit',
        (tester) async {
          me.value = member(Role.chargeFinances, books: const ['b1', 'b2']);
          await world.putBook(book('b2', 'Studio'));
          await seed();
          await open(tester);
          await tapKey(tester, 'goal-deposit-g1');
          if (lost) {
            me.value = member(Role.chargeFinances, books: const ['b2']);
          } else {
            await world.putBook(book('b1', 'Caisse', archived: true));
          }
          await settle(tester);
          await tester.pumpAndSettle();
          expect(k('goal-move-save'), findsNothing);
          expect(find.byType(GoalsPage), findsOneWidget);
          expect(saying('Formulaire fermé'), findsOneWidget);
          expect(k('goal-g1'), lost ? findsNothing : findsOneWidget);
        },
      );
    }
  });

  testWidgets('400 px, texte à 1,6 : page et formulaires utilisables', (
    tester,
  ) async {
    me.value = member(Role.chargeFinances, books: const ['b1', 'b2']);
    await world.putBook(
      book(
        'b1',
        'Caisse de la rédaction et des correspondants',
        usd: maxAmountCents,
        cdf: maxAmountCents,
      ),
    );
    await world.putBook(book('b2', 'Studio'));
    await world.putGoal(
      goal(
        name: 'Remplacement de l’émetteur et de toute son antenne',
        targetCents: maxAmountCents,
        dueMs: DateTime.utc(2027, 3, 1).millisecondsSinceEpoch,
      ),
    );
    await world.putMove(goalMove('m1', 99999999));
    await open(tester, size: const Size(400, 800), scale: 1.6);
    await expectUsable(tester, ['goals-book', 'goals-add']);
    await tester.drag(find.byType(ListView), const Offset(0, -500));
    await frames(tester);
    await expectUsable(tester, [
      'goal-deposit-g1',
      'goal-withdraw-g1',
      'goal-edit-g1',
    ]);
    await tapKey(tester, 'goal-deposit-g1');
    await expectUsable(tester, [
      'goal-move-amount',
      'goal-move-cancel',
      'goal-move-save',
    ]);
    await tapKey(tester, 'goal-move-cancel');
    await tapKey(tester, 'goal-edit-g1');
    await expectUsable(tester, [
      'goal-name',
      'goal-target',
      'goal-due',
      'goal-due-clear',
      'goal-archive',
      'goal-form-cancel',
      'goal-save',
    ]);
    await tapKey(tester, 'goal-form-cancel');
    // La liste ne garde pas ce qui est hors de l'écran.
    await tester.drag(find.byType(ListView), const Offset(0, 300));
    await frames(tester);
    await tapKey(tester, 'goals-add');
    await expectUsable(tester, [
      'goal-name',
      'goal-currency-usd',
      'goal-currency-cdf',
      'goal-save',
    ]);
  });
}
