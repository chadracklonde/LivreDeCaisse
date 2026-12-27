import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:livre_de_caisse/data/outbox.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/recurrence.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/ui/recurrences_page.dart';

import '../helpers/gated_firestore.dart';
import '../helpers/planning_screens.dart';
import '../helpers/receipt_screens.dart';

const _opPath = '$root/books/b1/operations/rec_r1_0';

Object _denied() =>
    FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied');

void main() {
  late GatedFirestore db;
  late PlanningWorld world;
  late ValueNotifier<Member> me;
  late Outbox box;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    box = Outbox(await SharedPreferences.getInstance());
    db = GatedFirestore();
    world = PlanningWorld(db, outbox: box);
    me = ValueNotifier(member(Role.chargeFinances));
    await world.putBook(book('b1', 'Caisse'));
    await world.putRate();
  });

  Future<void> open(
    WidgetTester tester, {
    Size size = tall,
    double scale = 1,
    DateTime? picked,
    String? initialBookId,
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
                  builder: (_, m, _) => RecurrencesPage(
                    me: m,
                    workspaceId: ws,
                    cash: world.cash,
                    now: () => receiptNow,
                    initialBookId: initialBookId,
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

  Future<Map<String, dynamic>> stored([String id = 'r1']) async =>
      (await db.doc('$root/books/b1/recurrences/$id').get()).data()!;

  Future<Map<String, dynamic>?> operation() async =>
      (await db.doc(_opPath).get()).data();

  /// La même échéance, enregistrée par un collègue.
  Future<void> recordedElsewhere() async {
    await world.putOp(spending('rec_r1_0', 12000));
    await world.putRecurrence(recurrence(nextIndex: 1, rev: 2));
  }

  testWidgets('ouverte sur un livre donné : c’est lui qui est montré, lu une '
      'seule fois', (tester) async {
    me.value = member(Role.chargeFinances, books: const ['b1', 'b2']);
    await world.putBook(book('b2', 'Studio'));
    await world.putRecurrence(recurrence());
    await world.putRecurrence(recurrence(id: 'r2', bookId: 'b2'));
    await open(tester, initialBookId: 'b2');
    expect(k('rec-r2'), findsOneWidget);
    expect(k('rec-r1'), findsNothing);
    expect(k('rec-validate-r2'), findsOneWidget);
    expect(world.recurrences.asked, ['b2']);
  });

  testWidgets('ouverte sur un livre retiré : le premier livre est '
      'montré', (tester) async {
    await world.putRecurrence(recurrence());
    await open(tester, initialBookId: 'b9');
    expect(k('rec-r1'), findsOneWidget);
  });

  group('échéances', () {
    testWidgets('trois dues : comptées, seule la plus ancienne se '
        'valide', (tester) async {
      await world.putRecurrence(recurrence());
      await open(tester);
      expect(within('rec-r1', 'Échéances à traiter : 3'), findsOneWidget);
      expect(within('rec-r1', 'La plus ancienne : 30/09/2026'), findsOneWidget);
      expect(within('rec-r1', '30/10/2026'), findsNothing);
      expect(within('rec-r1', '120,00 \$'), findsOneWidget);
      expect(k('rec-validate-r1'), findsOneWidget);
      expect(k('rec-skip-r1'), findsOneWidget);
      expect(saying('à confirmer'), findsNothing);
    });

    testWidgets('rien de dû : la prochaine est dite, rien à valider', (
      tester,
    ) async {
      await world.putRecurrence(recurrence(nextIndex: 3));
      await open(tester);
      expect(
        within('rec-r1', 'Prochaine échéance : 30/12/2026'),
        findsOneWidget,
      );
      expect(k('rec-validate-r1'), findsNothing);
      expect(k('rec-skip-r1'), findsNothing);
    });

    testWidgets('très en retard : « 24 ou plus »', (tester) async {
      await world.putRecurrence(
        recurrence(frequency: Frequency.weekly, startMs: dayMs(2025, 1, 1)),
      );
      await open(tester);
      expect(
        within('rec-r1', 'Échéances à traiter : 24 ou plus'),
        findsOneWidget,
      );
    });

    testWidgets('suspendue : rien n’est à valider', (tester) async {
      await world.putRecurrence(recurrence(active: false));
      await open(tester);
      expect(within('rec-r1', 'Suspendue'), findsOneWidget);
      expect(within('rec-r1', 'à traiter'), findsNothing);
      expect(k('rec-validate-r1'), findsNothing);
      expect(k('rec-suspend-r1'), findsNothing);
      expect(k('rec-resume-r1'), findsOneWidget);
    });
  });

  group('pas confirmé', () {
    for (final (name, set) in <(String, void Function(Cut))>[
      ('du cache', (c) => c.offline = true),
      ('en cours d’envoi', (c) => c.sending = true),
    ]) {
      testWidgets('$name : à confirmer', (tester) async {
        await world.putRecurrence(recurrence());
        set(world.recurrences.cut);
        await open(tester);
        expect(
          within('rec-r1', 'Échéances à traiter : 3 — à confirmer'),
          findsOneWidget,
        );
      });
    }

    testWidgets('liste vide du cache : pas « aucune »', (tester) async {
      world.recurrences.cut.offline = true;
      await open(tester);
      expect(saying('Aucune récurrence'), findsNothing);
      expect(k('recurrences-not-received'), findsOneWidget);
    });

    testWidgets('illisible : dite, pas « aucune »', (tester) async {
      world.recurrences.cut.skipped = 1;
      await open(tester);
      expect(saying('1 récurrence illisible'), findsOneWidget);
      expect(saying('Aucune récurrence'), findsNothing);
    });

    testWidgets('vide et confirmée : aucune', (tester) async {
      await open(tester);
      expect(saying('Aucune récurrence'), findsOneWidget);
    });

    testWidgets('lecture coupée : retirée, à réessayer', (tester) async {
      await world.putRecurrence(recurrence());
      await open(tester);
      world.recurrences.cut.fail();
      await settle(tester);
      expect(k('rec-r1'), findsNothing);
      await tapKey(tester, 'recurrences-retry');
      expect(k('rec-r1'), findsOneWidget);
    });
  });

  group('valider', () {
    testWidgets('montant et date modifiables, puis la suivante', (
      tester,
    ) async {
      await world.putRecurrence(recurrence(note: 'Bailleur'));
      await open(tester, picked: DateTime(2026, 12, 20));
      await tapKey(tester, 'rec-validate-r1');
      expect(saying('Échéance du 30/09/2026'), findsOneWidget);
      expect(find.text('Date : 22/12/2026'), findsOneWidget);
      expect(find.widgetWithText(TextFormField, '120'), findsOneWidget);
      await tester.enterText(k('rec-validate-amount'), '125,50');
      await tapKey(tester, 'rec-validate-date');
      expect(find.text('Date : 20/12/2026'), findsOneWidget);
      await tapKey(tester, 'rec-validate-save');
      expect(k('rec-validate-save'), findsNothing);
      final o = (await operation())!;
      expect((o['amountCents'], o['kind']), (12550, 'out'));
      expect(o['date'], dayMs(2026, 12, 20));
      expect(o['note'], 'Bailleur\nÉchéance du 30/09/2026');
      expect(saying('enregistrée dans « Caisse »'), findsOneWidget);
      expect(within('rec-r1', 'Échéances à traiter : 2'), findsOneWidget);
      expect(within('rec-r1', 'La plus ancienne : 30/10/2026'), findsOneWidget);
      // Le montant habituel ne change pas.
      expect((await stored())['amountCents'], 12000);
    });

    testWidgets('double appui : un seul envoi', (tester) async {
      await world.putRecurrence(recurrence());
      await open(tester);
      await tapKey(tester, 'rec-validate-r1');
      final save = tester
          .widget<ButtonStyleButton>(k('rec-validate-save'))
          .onPressed!;
      save();
      save();
      await settle(tester);
      expect(world.recurrences.validations, 1);
    });

    testWidgets('hors ligne : le formulaire se ferme, et la même échéance ne '
        'se revalide pas', (tester) async {
      await world.putRecurrence(recurrence());
      await open(tester);
      db.gate = Completer<void>();
      await tapKey(tester, 'rec-validate-r1');
      await tapKey(tester, 'rec-validate-save');
      expect(k('rec-validate-save'), findsNothing);
      expect(enabled(tester, 'rec-validate-r1'), isFalse);
      expect(enabled(tester, 'rec-skip-r1'), isFalse);
      await tester.pump(const Duration(seconds: 2));
      await frames(tester);
      expect(saying('en attente d\'envoi'), findsOneWidget);
      db.gate!.complete();
      await settle(tester);
      expect(within('rec-r1', 'Échéances à traiter : 2'), findsOneWidget);
      expect(enabled(tester, 'rec-validate-r1'), isTrue);
    });

    for (final late in [false, true]) {
      testWidgets(
        'déjà enregistrée ailleurs${late ? ', réponse tardive' : ''} : dit, '
        'sans erreur',
        (tester) async {
          await world.putRecurrence(recurrence());
          await open(tester);
          db.gate = Completer<void>();
          await tapKey(tester, 'rec-validate-r1');
          await tapKey(tester, 'rec-validate-save');
          if (late) {
            await tester.pump(const Duration(seconds: 6));
            await frames(tester);
          }
          await recordedElsewhere();
          db.gate!.completeError(_denied());
          await settle(tester);
          if (late) {
            // Le message d'attente finit d'abord.
            await tester.pump(const Duration(seconds: 4));
            await frames(tester);
          }
          expect(
            find.text('Cette échéance était déjà enregistrée.'),
            findsOneWidget,
          );
          expect(saying('n\'a pas été enregistrée'), findsNothing);
          expect(saying('enregistrée dans « Caisse »'), findsNothing);
          expect(box.pending, isEmpty);
          expect(box.refused, isEmpty);
        },
      );
    }

    testWidgets('refusée, la récurrence ayant changé : erreur dite, puis à '
        'refaire', (tester) async {
      await world.putRecurrence(recurrence());
      await open(tester);
      db.gate = Completer<void>();
      await tapKey(tester, 'rec-validate-r1');
      await tapKey(tester, 'rec-validate-save');
      await world.putRecurrence(recurrence(amountCents: 13000, rev: 2));
      db.gate!.completeError(_denied());
      await settle(tester);
      db.gate = null;
      expect(saying('n\'a pas été enregistrée'), findsOneWidget);
      expect(saying('déjà enregistrée'), findsNothing);
      expect(box.refused, hasLength(1));
      await tapKey(tester, 'rec-validate-r1');
      await tapKey(tester, 'rec-validate-save');
      expect((await operation())!['amountCents'], 13000);
      expect(box.refused, isEmpty);
    });

    testWidgets('changée ou plus lue pendant la saisie : rien ne part', (
      tester,
    ) async {
      await world.putRecurrence(recurrence());
      await open(tester);
      await tapKey(tester, 'rec-validate-r1');
      await world.putRecurrence(recurrence(nextIndex: 1, rev: 2));
      await settle(tester);
      await tapKey(tester, 'rec-validate-save');
      expect(saying('vient de changer'), findsOneWidget);
      world.recurrences.cut.fail();
      await settle(tester);
      await tapKey(tester, 'rec-validate-save');
      expect(saying('n\'est plus lue'), findsOneWidget);
      expect(world.recurrences.validations, 0);
    });

    testWidgets('sans taux : dit, et rien ne part', (tester) async {
      for (final d in (await db.collection('$root/rates').get()).docs) {
        await d.reference.delete();
      }
      await world.putRecurrence(recurrence());
      await open(tester);
      await tapKey(tester, 'rec-validate-r1');
      expect(saying('Fixez d\'abord le taux du jour'), findsOneWidget);
      expect(enabled(tester, 'rec-validate-save'), isFalse);
    });

    testWidgets('date après demain : refusée', (tester) async {
      await world.putRecurrence(recurrence());
      await open(tester, picked: DateTime(2026, 12, 24));
      await tapKey(tester, 'rec-validate-r1');
      await tapKey(tester, 'rec-validate-date');
      await tapKey(tester, 'rec-validate-save');
      expect(saying('ne peut pas dépasser demain'), findsOneWidget);
      expect(world.recurrences.validations, 0);
    });
  });

  group('modification pas encore confirmée', () {
    testWidgets('suspension hors ligne : rien à valider avant la '
        'réponse', (tester) async {
      await world.putRecurrence(recurrence());
      await open(tester);
      db.gate = Completer<void>();
      await tapKey(tester, 'rec-suspend-r1');
      // Le vrai cache montrerait déjà la suite, encore en attente.
      await world.putRecurrence(recurrence(rev: 2));
      await settle(tester);
      expect(enabled(tester, 'rec-skip-r1'), isTrue);
      expect(enabled(tester, 'rec-validate-r1'), isFalse);
      expect(within('rec-r1', 'payée deux fois'), findsOneWidget);
    });

    testWidgets('laissée avant un redémarrage : de même, puis permis', (
      tester,
    ) async {
      world.recurrences.waiting = true;
      await world.putRecurrence(recurrence());
      await open(tester);
      expect(enabled(tester, 'rec-validate-r1'), isFalse);
      world.recurrences.waiting = false;
      await world.putRecurrence(recurrence(rev: 2));
      await settle(tester);
      expect(enabled(tester, 'rec-validate-r1'), isTrue);
      expect(within('rec-r1', 'payée deux fois'), findsNothing);
    });

    testWidgets('le formulaire ne promet rien des saisies à la main', (
      tester,
    ) async {
      world.recurrences.cut.offline = true;
      await world.putRecurrence(recurrence());
      await open(tester);
      await tapKey(tester, 'rec-validate-r1');
      expect(saying('saisie à la main'), findsOneWidget);
      expect(saying('pas enregistrée deux fois'), findsNothing);
    });
  });

  testWidgets('version d’un collègue de même révision : rien ne part', (
    tester,
  ) async {
    await world.putRecurrence(recurrence(rev: 2));
    await open(tester);
    await tapKey(tester, 'rec-validate-r1');
    await world.putRecurrence(
      recurrence(rev: 2, amountCents: 13000, updatedByUid: 'fin2'),
    );
    await settle(tester);
    await tapKey(tester, 'rec-validate-save');
    expect(saying('vient de changer'), findsOneWidget);
    expect(world.recurrences.validations, 0);
  });

  group('passer', () {
    testWidgets('demande d’abord ; la caisse ne bouge pas', (tester) async {
      await world.putRecurrence(recurrence());
      await open(tester);
      await tapKey(tester, 'rec-skip-r1');
      expect(saying('30/09/2026'), findsWidgets);
      await tapKey(tester, 'rec-skip-no');
      expect(world.recurrences.skips, 0);
      await tapKey(tester, 'rec-skip-r1');
      await tapKey(tester, 'rec-skip-yes');
      expect((await stored())['nextIndex'], 1);
      expect(await operation(), isNull);
      expect(within('rec-r1', 'Échéances à traiter : 2'), findsOneWidget);
    });

    testWidgets('changée pendant la question : rien n’est passé', (
      tester,
    ) async {
      await world.putRecurrence(recurrence());
      await open(tester);
      await tapKey(tester, 'rec-skip-r1');
      await world.putRecurrence(recurrence(nextIndex: 1, rev: 2));
      await settle(tester);
      await tapKey(tester, 'rec-skip-yes');
      expect(world.recurrences.skips, 0);
      expect(saying('vient de changer'), findsOneWidget);
    });
  });

  group('suspendre et reprendre', () {
    testWidgets('suspendre, puis reprendre sans rien manquer', (tester) async {
      await world.putRecurrence(recurrence(nextIndex: 3));
      await open(tester);
      await tapKey(tester, 'rec-suspend-r1');
      expect((await stored())['active'], false);
      await tapKey(tester, 'rec-resume-r1');
      final r = await stored();
      expect((r['active'], r['nextIndex'], r['rev']), (true, 3, 3));
    });

    testWidgets('quatre manquées : passées à la suite', (tester) async {
      await world.putRecurrence(
        recurrence(startMs: dayMs(2026, 8, 31), active: false),
      );
      await open(tester);
      await tapKey(tester, 'rec-resume-r1');
      expect(find.text('Passer les 4 échéances manquées ?'), findsOneWidget);
      await tapKey(tester, 'rec-missed-cancel');
      expect((await stored())['active'], false);
      await tapKey(tester, 'rec-resume-r1');
      await tapKey(tester, 'rec-missed-skip');
      expect(world.recurrences.skips, 4);
      final r = await stored();
      expect((r['active'], r['nextIndex'], r['rev']), (true, 4, 6));
      expect(await world.docs('operations'), isEmpty);
      expect(
        within('rec-r1', 'Prochaine échéance : 31/12/2026'),
        findsOneWidget,
      );
    });

    for (final (name, failing, text) in [
      ('un passage refusé, reprise acceptée', 1, 'Récurrence reprise, mais'),
      (
        'reprise refusée',
        0,
        'Reprise de « Loyer du studio » : reprise refusée',
      ),
    ]) {
      testWidgets('$name : c’est la dernière écriture qui compte', (
        tester,
      ) async {
        world.recurrences
          ..refusedSkip = failing
          ..refuseResume = failing == 0;
        await world.putRecurrence(recurrence(active: false));
        await open(tester);
        await tapKey(tester, 'rec-resume-r1');
        await tapKey(tester, 'rec-missed-skip');
        expect(saying(text), findsOneWidget);
        expect((await stored())['active'], failing == 1);
      });
    }

    testWidgets('les garder : reprise, toutes à traiter', (tester) async {
      await world.putRecurrence(recurrence(active: false));
      await open(tester);
      await tapKey(tester, 'rec-resume-r1');
      await tapKey(tester, 'rec-missed-keep');
      expect(world.recurrences.skips, 0);
      expect(within('rec-r1', 'Échéances à traiter : 3'), findsOneWidget);
    });

    testWidgets('celle d’aujourd’hui n’est pas manquée', (tester) async {
      await world.putRecurrence(
        recurrence(startMs: dayMs(2026, 11, 22), active: false),
      );
      await open(tester);
      await tapKey(tester, 'rec-resume-r1');
      expect(find.text('Passer l\'échéance manquée ?'), findsOneWidget);
      await tapKey(tester, 'rec-missed-skip');
      expect(within('rec-r1', 'Échéances à traiter : 1'), findsOneWidget);
      expect(within('rec-r1', 'Échéance : 22/12/2026'), findsOneWidget);
    });

    testWidgets('plus de 24 manquées : les 24 premières, et le reste '
        'est dit', (tester) async {
      await world.putRecurrence(
        recurrence(
          frequency: Frequency.weekly,
          startMs: dayMs(2025, 1, 1),
          active: false,
        ),
      );
      await open(tester);
      await tapKey(tester, 'rec-resume-r1');
      expect(
        find.text('Passer les 24 premières échéances manquées ?'),
        findsOneWidget,
      );
      expect(saying('D\'autres resteront à traiter'), findsOneWidget);
      await tapKey(tester, 'rec-missed-skip');
      expect((await stored())['nextIndex'], 24);
    });
  });

  group('formulaire', () {
    testWidgets('nouvelle récurrence', (tester) async {
      await open(tester, picked: DateTime(2026, 12, 31));
      await tapKey(tester, 'recurrences-add');
      await tapKey(tester, 'rec-save');
      expect(saying('Saisissez le titre'), findsOneWidget);
      expect(saying('Choisissez une catégorie'), findsOneWidget);
      await tester.enterText(k('rec-title'), 'Internet');
      await tester.enterText(k('rec-amount'), '45');
      await tapKey(tester, 'rec-currency-usd');
      await tapKey(tester, 'rec-category');
      await tester.tap(find.text('Factures & Taxes').last);
      await settle(tester);
      await tapKey(tester, 'rec-start');
      await tapKey(tester, 'rec-save');
      expect(k('rec-save'), findsNothing);
      final r = (await world.docs('recurrences')).single;
      expect((r['title'], r['kind']), ('Internet', 'out'));
      expect((r['amountCents'], r['currency']), (4500, 'USD'));
      expect((r['frequency'], r['startMs']), ('monthly', dayMs(2026, 12, 31)));
      expect((r['nextIndex'], r['rev'], r['active']), (0, 1, true));
    });

    testWidgets('départ passé : les échéances déjà dues sont annoncées', (
      tester,
    ) async {
      await open(tester, picked: DateTime(2026, 10, 1));
      await tapKey(tester, 'recurrences-add');
      await tapKey(tester, 'rec-start');
      expect(saying('3 échéances déjà dues'), findsOneWidget);
    });

    testWidgets('au rang 0, départ et fréquence se corrigent ; ensuite, '
        'ils sont figés', (tester) async {
      await world.putRecurrence(recurrence());
      await open(tester);
      await tapKey(tester, 'rec-edit-r1');
      expect(k('rec-start'), findsOneWidget);
      expect(k('rec-frequency'), findsOneWidget);
      await tapKey(tester, 'rec-form-cancel');
      await world.putRecurrence(recurrence(nextIndex: 1, rev: 2));
      await settle(tester);
      await tapKey(tester, 'rec-edit-r1');
      expect(k('rec-start'), findsNothing);
      expect(k('rec-frequency'), findsNothing);
      expect(saying('ne changent plus'), findsOneWidget);
      await tester.enterText(k('rec-title'), 'Bail');
      await tapKey(tester, 'rec-save');
      final r = await stored();
      expect((r['title'], r['nextIndex'], r['rev']), ('Bail', 1, 3));
    });

    testWidgets('changée pendant la correction : rien n’est écrasé', (
      tester,
    ) async {
      await world.putRecurrence(recurrence());
      await open(tester);
      await tapKey(tester, 'rec-edit-r1');
      await tester.enterText(k('rec-title'), 'Bail');
      await world.putRecurrence(recurrence(amountCents: 13000, rev: 2));
      await settle(tester);
      await tapKey(tester, 'rec-save');
      expect(saying('vient de changer'), findsOneWidget);
      expect(world.recurrences.saves, 0);
    });

    testWidgets('supprimer demande d’abord', (tester) async {
      await world.putRecurrence(recurrence());
      await open(tester);
      await tapKey(tester, 'rec-edit-r1');
      await tapKey(tester, 'rec-delete');
      expect(saying('restent dans le livre'), findsOneWidget);
      await tapKey(tester, 'rec-delete-no');
      expect(await world.docs('recurrences'), hasLength(1));
      await tapKey(tester, 'rec-delete');
      await tapKey(tester, 'rec-delete-yes');
      expect(await world.docs('recurrences'), isEmpty);
      expect(k('rec-save'), findsNothing);
    });
  });

  group('accès', () {
    testWidgets('caissier : la page ne s’ouvre pas', (tester) async {
      me.value = member(Role.caissier);
      await open(tester);
      await tester.pumpAndSettle();
      expect(find.byType(RecurrencesPage), findsNothing);
    });

    testWidgets('livre archivé : lecture seule', (tester) async {
      await world.putBook(book('b1', 'Caisse', archived: true));
      await world.putRecurrence(recurrence());
      await open(tester);
      expect(saying('lecture seule'), findsOneWidget);
      for (final key in [
        'recurrences-add',
        'rec-validate-r1',
        'rec-skip-r1',
        'rec-suspend-r1',
        'rec-edit-r1',
      ]) {
        expect(k(key), findsNothing, reason: key);
      }
    });

    for (final (name, button, key) in [
      ('la validation', 'rec-validate-r1', 'rec-validate-save'),
      ('la question', 'rec-skip-r1', 'rec-skip-yes'),
    ]) {
      testWidgets('livre retiré pendant $name : fermée, données '
          'retirées', (tester) async {
        me.value = member(Role.chargeFinances, books: const ['b1', 'b2']);
        await world.putBook(book('b2', 'Studio'));
        await world.putRecurrence(recurrence());
        await open(tester);
        await tapKey(tester, button);
        me.value = member(Role.chargeFinances, books: const ['b2']);
        await settle(tester);
        await tester.pumpAndSettle();
        expect(k(key), findsNothing);
        expect(k('rec-r1'), findsNothing);
        expect(saying('Formulaire fermé'), findsOneWidget);
        expect(world.recurrences.validations + world.recurrences.skips, 0);
      });
    }
  });

  testWidgets('400 px, texte à 1,6 : page et formulaires utilisables', (
    tester,
  ) async {
    me.value = member(Role.chargeFinances, books: const ['b1', 'b2']);
    await world.putBook(
      book('b1', 'Caisse de la rédaction et des correspondants'),
    );
    await world.putBook(book('b2', 'Studio'));
    await world.putRecurrence(
      recurrence(
        title: 'Location de la salle d’enregistrement et de ses équipements',
        amountCents: maxAmountCents,
        note: 'n' * 500,
      ),
    );
    await open(tester, size: const Size(400, 800), scale: 1.6);
    await expectUsable(tester, ['recurrences-book', 'recurrences-add']);
    await tester.drag(find.byType(ListView), const Offset(0, -500));
    await frames(tester);
    await expectUsable(tester, [
      'rec-validate-r1',
      'rec-skip-r1',
      'rec-suspend-r1',
      'rec-edit-r1',
    ]);
    await tapKey(tester, 'rec-validate-r1');
    await expectUsable(tester, [
      'rec-validate-amount',
      'rec-validate-date',
      'rec-validate-cancel',
      'rec-validate-save',
    ]);
    await tapKey(tester, 'rec-validate-cancel');
    await tapKey(tester, 'rec-skip-r1');
    await expectUsable(tester, ['rec-skip-no', 'rec-skip-yes']);
    await tapKey(tester, 'rec-skip-no');
    await tapKey(tester, 'rec-edit-r1');
    await expectUsable(tester, [
      'rec-title',
      'rec-kind-in',
      'rec-kind-out',
      'rec-amount',
      'rec-currency-usd',
      'rec-currency-cdf',
      'rec-category',
      'rec-frequency',
      'rec-start',
      'rec-note',
      'rec-delete',
      'rec-form-cancel',
      'rec-save',
    ]);
    await tapKey(tester, 'rec-form-cancel');
    await world.putRecurrence(recurrence(active: false, rev: 2));
    await settle(tester);
    await tapKey(tester, 'rec-resume-r1');
    await expectUsable(tester, [
      'rec-missed-cancel',
      'rec-missed-keep',
      'rec-missed-skip',
    ]);
  });
}
