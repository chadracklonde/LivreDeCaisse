import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/data/operation_repository.dart';
import 'package:livre_de_caisse/data/pending_writes.dart';
import 'package:livre_de_caisse/data/planning_repository.dart';
import 'package:livre_de_caisse/domain/budget.dart';
import 'package:livre_de_caisse/domain/goal.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/role.dart';

import '../helpers/gated_firestore.dart';
import '../helpers/planning_screens.dart' show budget, goal, goalMove;
import '../helpers/receipt_screens.dart' show member, root, ws;
import '../helpers/scripted_firestore.dart';

const _budgets = '$root/books/b1/budgets';

/// Base dont les transactions échouent tant que [failure] est renseignée.
class _FlakyFirestore extends GatedFirestore {
  Object? failure;

  /// Transactions encore acceptées avant l'échec.
  int allowed = 0;
  int transactions = 0;

  /// Lancé avant chaque transaction : un collègue écrit entre-temps.
  Future<void> Function()? before;

  @override
  Future<T> runTransaction<T>(
    TransactionHandler<T> transactionHandler, {
    Duration timeout = const Duration(seconds: 30),
    int maxAttempts = 5,
  }) async {
    transactions++;
    await before?.call();
    if (failure case final error? when allowed-- <= 0) throw error;
    return super.runTransaction(transactionHandler);
  }
}

void main() {
  final fin = member(Role.chargeFinances);
  final now = DateTime.utc(2026, 12, 22, 12);
  late _FlakyFirestore db;
  late PendingWrites pending;
  late PlanningRepository repo;

  setUp(() {
    db = _FlakyFirestore();
    pending = PendingWrites();
    repo = PlanningRepository(db, pending, now: () => now);
  });

  Future<void> put(Budget b) =>
      db.doc('$root/books/${b.bookId}/budgets/${b.id}').set(b.toMap());

  Future<Map<String, dynamic>?> read(String id) async =>
      (await db.doc('$_budgets/$id').get()).data();

  Matcher refusal(String part) => throwsA(
    isA<OperationException>().having(
      (e) => e.messageFr,
      'motif',
      contains(part),
    ),
  );

  group('lecture', () {
    test(
      'le mois demandé seul, dans l’ordre des catégories puis USD, CDF',
      () async {
        await put(budget(currency: Currency.cdf));
        await put(budget());
        await put(budget(categoryId: 'loyerLocaux'));
        await put(budget(month: 11, categoryId: 'autre'));
        await put(budget(year: 2025, categoryId: 'autre'));
        final l = await repo.watchBudgets(ws, 'b1', 2026, 12).first;
        expect(
          [for (final b in l.value) b.id],
          [
            '2026-12-loyerLocaux-USD',
            '2026-12-fournitures-USD',
            '2026-12-fournitures-CDF',
          ],
        );
        expect(l.value.first.bookId, 'b1');
        expect(l.skipped, 0);
      },
    );

    test('document illisible : compté, pas montré', () async {
      await put(budget());
      await db.doc('$_budgets/x').set({'year': 2026, 'month': 12});
      final l = await repo.watchBudgets(ws, 'b1', 2026, 12).first;
      expect(l.value, hasLength(1));
      expect(l.skipped, 1);
    });

    test('cache et écriture en attente : non confirmés', () async {
      final scripted = ScriptedFirestore();
      final seen = <Loaded<List<Budget>>>[];
      final sub = PlanningRepository(
        scripted,
        pending,
      ).watchBudgets(ws, 'b1', 2026, 12).listen(seen.add);
      scripted
        ..emitQuery(_budgets, {budget().id: budget().toMap()}, cache: true)
        ..emitQuery(_budgets, {budget().id: budget().toMap()}, pending: true)
        ..emitQuery(_budgets, {budget().id: budget().toMap()});
      await pumpEventQueue();
      expect([for (final l in seen) l.fromCache], [true, true, false]);
      await sub.cancel();
    });
  });

  group('lire une fois', () {
    test(
      'ce mois seul, dans l’ordre des catégories ; illisible compté',
      () async {
        await put(budget(categoryId: 'autre'));
        await put(budget());
        await put(budget(month: 11));
        await db.doc('$_budgets/x').set({'year': 2026, 'month': 12});
        final l = await repo.readBudgets(ws, 'b1', 2026, 12);
        expect(
          [for (final b in l.value) b.categoryId],
          ['fournitures', 'autre'],
        );
        expect((l.fromCache, l.skipped), (false, 1));
      },
    );

    test('hors ligne : le cache, pas confirmé ; un refus ressort', () async {
      var code = 'unavailable';
      final scripted = ScriptedFirestore()
        ..onGet = (_, source) => source == Source.server
            ? throw FirebaseException(plugin: 'f', code: code)
            : {budget().id: budget().toMap()};
      final repo = PlanningRepository(scripted, pending);
      final l = await repo.readBudgets(ws, 'b1', 2026, 12);
      expect((l.value.length, l.fromCache), (1, true));
      code = 'permission-denied';
      await expectLater(
        repo.readBudgets(ws, 'b1', 2026, 12),
        throwsA(isA<FirebaseException>()),
      );
    });
  });

  group('enregistrer et supprimer', () {
    test(
      'porte son auteur et l’heure, quoi que dise le budget donné',
      () async {
        await repo.saveBudget(ws, fin, budget());
        expect(await read('2026-12-fournitures-USD'), {
          ...budget().toMap(),
          'updatedByUid': fin.uid,
          'updatedByName': 'Awa',
          'updatedAt': now.millisecondsSinceEpoch,
        });
        await repo.saveBudget(ws, fin, budget(amountCents: 5));
        expect((await read('2026-12-fournitures-USD'))!['amountCents'], 5);
        await repo.deleteBudget(ws, fin, budget());
        expect(await read('2026-12-fournitures-USD'), isNull);
      },
    );

    test(
      'remis à Firestore : dit sans attendre le serveur, et compté',
      () async {
        final gate = db.gate = Completer<void>();
        var sent = 0;
        final save = repo.saveBudget(ws, fin, budget(), onSent: () => sent++);
        final delete = repo.deleteBudget(
          ws,
          fin,
          budget(month: 11),
          onSent: () => sent++,
        );
        expect(sent, 2);
        expect(pending.current, 2);
        gate.complete();
        await Future.wait([save, delete]);
        expect(pending.current, 0);
      },
    );

    test('refus du serveur : motif en français', () async {
      final gate = db.gate = Completer<void>();
      final save = repo.saveBudget(ws, fin, budget());
      final check = expectLater(save, refusal('archivé'));
      gate.completeError(
        FirebaseException(plugin: 'firestore', code: 'permission-denied'),
      );
      await check;
    });

    for (final (name, who, part) in [
      ('caissier', member(Role.caissier), 'Directeur'),
      (
        'Chargé sans ce livre',
        member(Role.chargeFinances, books: const ['b2']),
        'accès à ce livre',
      ),
      (
        'révoqué',
        Member(
          uid: 'x',
          displayName: 'X',
          email: 'x@radio.test',
          role: Role.chargeFinances,
          status: MemberStatus.revoked,
          bookIds: const ['b1'],
        ),
        'Directeur',
      ),
    ]) {
      test('$name : refusé avant tout envoi', () async {
        await expectLater(repo.saveBudget(ws, who, budget()), refusal(part));
        await expectLater(repo.deleteBudget(ws, who, budget()), refusal(part));
        await expectLater(
          repo.copyPreviousMonth(ws, who, 'b1', 2026, 12),
          refusal(part),
        );
        expect(await read(budget().id), isNull);
      });
    }

    for (final (name, b) in [
      ('montant nul', budget(amountCents: 0)),
      ('montant énorme', budget(amountCents: maxAmountCents + 1)),
      ('mois 13', budget(month: 13)),
      ('année 1999', budget(year: 1999)),
      ('année 2100', budget(year: 2100)),
      ('catégorie inconnue', budget(categoryId: 'x')),
    ]) {
      test('$name : refusé', () async {
        await expectLater(
          repo.saveBudget(ws, fin, b),
          throwsA(isA<OperationException>()),
        );
      });
    }
  });

  group('reprendre le mois précédent', () {
    test('trois en novembre, un déjà en décembre : deux écrits', () async {
      await put(budget(month: 11));
      await put(budget(month: 11, categoryId: 'autre', amountCents: 700));
      await put(budget(month: 11, currency: Currency.cdf));
      await put(budget(amountCents: 4200));
      expect(await repo.copyPreviousMonth(ws, fin, 'b1', 2026, 12), 2);
      expect(
        await read('2026-12-fournitures-USD'),
        budget(amountCents: 4200).toMap(),
      );
      expect(await read('2026-12-autre-USD'), {
        ...budget(categoryId: 'autre', amountCents: 700).toMap(),
        'updatedByUid': fin.uid,
        'updatedByName': 'Awa',
        'updatedAt': now.millisecondsSinceEpoch,
      });
      expect(await read('2026-12-fournitures-CDF'), isNotNull);
      expect(await read('2026-11-fournitures-USD'), budget(month: 11).toMap());
      // Rien de plus la seconde fois.
      expect(await repo.copyPreviousMonth(ws, fin, 'b1', 2026, 12), 0);
      expect(pending.current, 0);
    });

    test('janvier reprend décembre de l’année d’avant', () async {
      await put(budget());
      expect(await repo.copyPreviousMonth(ws, fin, 'b1', 2027, 1), 1);
      expect(await read('2027-01-fournitures-USD'), isNotNull);
    });

    test('budget illisible : les autres sont repris, et c’est dit', () async {
      await put(budget(month: 11));
      await db.doc('$_budgets/x').set({'year': 2026, 'month': 11});
      await expectLater(
        repo.copyPreviousMonth(ws, fin, 'b1', 2026, 12),
        refusal('1 budget illisible en novembre 2026 : pas repris. 1 budget'),
      );
      expect(await read(budget().id), isNotNull);
    });

    test('rien à reprendre : zéro', () async {
      expect(await repo.copyPreviousMonth(ws, fin, 'b1', 2026, 12), 0);
      expect(db.transactions, 0);
    });

    test('créé par un collègue entre-temps : jamais écrasé', () async {
      await put(budget(month: 11));
      db.before = () => put(budget(amountCents: 4200));
      expect(await repo.copyPreviousMonth(ws, fin, 'b1', 2026, 12), 0);
      expect((await read(budget().id))!['amountCents'], 4200);
    });

    test(
      'sans réponse du serveur : rien n’est lu du cache, et c’est dit',
      () async {
        final scripted = ScriptedFirestore()
          ..onGet = (_, source) => source == Source.server
              ? throw FirebaseException(plugin: 'f', code: 'unavailable')
              : <String, JsonMap>{};
        await expectLater(
          PlanningRepository(
            scripted,
            pending,
          ).copyPreviousMonth(ws, fin, 'b1', 2026, 12),
          refusal('connexion'),
        );
        expect(scripted.gets.map((g) => g.$2), everyElement(Source.server));
        expect(scripted.commits, isEmpty);
      },
    );

    test('refusé : archivé ou droits changés', () async {
      await put(budget(month: 11));
      db.failure = FirebaseException(plugin: 'f', code: 'permission-denied');
      await expectLater(
        repo.copyPreviousMonth(ws, fin, 'b1', 2026, 12),
        refusal('archivé'),
      );
    });

    test('coupé en route : dit combien, et qu’on peut recommencer', () async {
      await put(budget(month: 11));
      await put(budget(month: 11, categoryId: 'autre'));
      db
        ..failure = FirebaseException(plugin: 'f', code: 'unavailable')
        ..allowed = 1;
      await expectLater(
        repo.copyPreviousMonth(ws, fin, 'b1', 2026, 12),
        refusal('1 budget repris sur 2'),
      );
      db.failure = null;
      expect(await repo.copyPreviousMonth(ws, fin, 'b1', 2026, 12), 1);
    });
  });

  group('objectifs', () {
    const goals = '$root/books/b1/goals', moves = '$root/books/b1/goalMoves';

    Future<void> putGoal(Goal g) => db.doc('$goals/${g.id}').set(g.toMap());
    Future<void> putMove(GoalMove m) => db.doc('$moves/${m.id}').set(m.toMap());
    Future<List<Map<String, dynamic>>> all(String path) async => [
      for (final d in (await db.collection(path).get()).docs) d.data(),
    ];

    test('chaque objectif avec son état, dans l’ordre', () async {
      await putGoal(goal(id: 'old', archived: true));
      await putGoal(goal());
      await putMove(goalMove('m1', 20000));
      await putMove(goalMove('m2', -5000));
      await putMove(goalMove('m3', 700, goalId: 'old'));
      final l = await repo
          .watchGoals(ws, 'b1')
          .firstWhere((l) => l.value.every((v) => v.state.complete));
      expect(
        [for (final v in l.value) (v.goal.id, v.state.savedCents)],
        [('g1', 15000), ('old', 700)],
      );
      expect((l.skipped, l.fromCache, l.pending), (0, false, false));
    });

    test(
      'objectif illisible compté ; mouvement illisible : incomplet',
      () async {
        await putGoal(goal());
        await db.doc('$goals/x').set({'name': 'X'});
        await db.doc('$moves/x').set({'goalId': 'g1'});
        await putMove(goalMove('m1', 100));
        final l = await repo
            .watchGoals(ws, 'b1')
            .firstWhere((l) => l.value.single.state.savedCents == 100);
        expect(l.skipped, 1);
        expect(l.value.single.state.complete, isFalse);
      },
    );

    test('incomplet tant que les mouvements ne sont pas confirmés', () async {
      final scripted = ScriptedFirestore();
      final seen = <String>[];
      final sub = PlanningRepository(scripted, pending)
          .watchGoals(ws, 'b1')
          .listen((l) {
            final s = l.value.single.state;
            seen.add(
              '${s.savedCents} ${s.complete ? 'sûr' : 'à confirmer'}'
              '${l.fromCache ? ' cache' : ''}${l.pending ? ' envoi' : ''}',
            );
          });
      final g = {'g1': goal().toMap()};
      final m = {'m1': goalMove('m1', 100).toMap()};
      scripted.emitQuery(goals, g, cache: true);
      await pumpEventQueue();
      scripted.emitQuery(goals, g, pending: true);
      await pumpEventQueue();
      scripted.emitQuery(goals, g);
      await pumpEventQueue();
      scripted.emitQuery(moves, m, cache: true);
      await pumpEventQueue();
      scripted.emitQuery(moves, m, pending: true);
      await pumpEventQueue();
      scripted.emitQuery(moves, m);
      await pumpEventQueue();
      expect(seen, [
        '0 à confirmer cache',
        '0 à confirmer envoi',
        '0 à confirmer',
        '100 à confirmer',
        '100 à confirmer',
        '100 sûr',
      ]);
      await sub.cancel();
      expect(scripted.listening, isEmpty);
    });

    for (final broken in [goals, moves]) {
      test('lecture coupée (${broken.split('/').last}) : plus rien', () async {
        final scripted = ScriptedFirestore();
        final seen = <Object>[];
        final sub = PlanningRepository(scripted, pending)
            .watchGoals(ws, 'b1')
            .listen(
              (l) => seen.add('état'),
              onError: (Object _) {
                seen.add('erreur');
              },
            );
        scripted
          ..emitQuery(goals, {'g1': goal().toMap()})
          ..emitQuery(moves, {});
        await pumpEventQueue();
        seen.clear();
        scripted.emitDocError(broken, StateError('coupé'));
        await pumpEventQueue();
        expect(seen, ['erreur']);
        // L'autre lecture ne remontre rien.
        expect(scripted.listening, isEmpty);
        await sub.cancel();
      });
    }

    test('créer rend l’identifiant, corriger garde le document', () async {
      final id = await repo.saveGoal(ws, fin, goal(id: '', name: ' Studio '));
      expect(id, isNotEmpty);
      expect((await db.doc('$goals/$id').get()).data(), {
        ...goal(name: 'Studio').toMap(),
        'updatedByUid': fin.uid,
        'updatedByName': 'Awa',
        'updatedAt': now.millisecondsSinceEpoch,
      });
      expect(await repo.saveGoal(ws, fin, goal(id: id, archived: true)), id);
      expect((await all(goals)).single['archived'], isTrue);
    });

    test('corriger n’écrit que ce qui change', () async {
      // Un collègue a changé la cible et archivé entre-temps.
      await putGoal(goal(targetCents: 70000, archived: true));
      await repo.saveGoal(ws, fin, goal(name: 'Studio'), before: goal());
      expect((await all(goals)).single, {
        ...goal(name: 'Studio', targetCents: 70000, archived: true).toMap(),
        'updatedByUid': fin.uid,
        'updatedByName': 'Awa',
        'updatedAt': now.millisecondsSinceEpoch,
      });
    });

    test('corriger sans rien changer : rien n’est écrit', () async {
      await putGoal(goal());
      var sent = 0;
      await repo.saveGoal(
        ws,
        fin,
        goal(name: 'Émetteur '),
        before: goal(),
        onSent: () => sent++,
      );
      expect(sent, 0);
      expect((await all(goals)).single, goal().toMap());
    });

    test('apport et retrait signés de leur auteur', () async {
      await repo.moveGoal(ws, fin, goal(), 5000);
      await repo.moveGoal(ws, fin, goal(), -5000);
      final docs = await all(moves);
      expect(docs.map((d) => d['amountCents']), unorderedEquals([5000, -5000]));
      expect(docs.first..remove('amountCents'), {
        'goalId': 'g1',
        'byUid': fin.uid,
        'byName': 'Awa',
        'at': now.millisecondsSinceEpoch,
      });
    });

    test('retrait supérieur au montant mis de côté : refusé', () async {
      await putMove(goalMove('m1', 3000));
      await putMove(goalMove('m2', 9000, goalId: 'autre'));
      await expectLater(
        repo.moveGoal(ws, fin, goal(), -3001),
        refusal('mis de côté'),
      );
      expect(await all(moves), hasLength(2));
    });

    test('remis à Firestore : dit sans attendre le serveur', () async {
      final gate = db.gate = Completer<void>();
      var sent = 0;
      final save = repo.saveGoal(ws, fin, goal(), onSent: () => sent++);
      final move = repo.moveGoal(ws, fin, goal(), 5, onSent: () => sent++);
      await pumpEventQueue();
      expect((sent, pending.current), (2, 2));
      gate.complete();
      await Future.wait([save, move]);
      expect(pending.current, 0);
    });

    test('refus du serveur : motif en français', () async {
      final gate = db.gate = Completer<void>();
      final checks = [
        expectLater(repo.saveGoal(ws, fin, goal()), refusal('archivé')),
        expectLater(repo.moveGoal(ws, fin, goal(), 5), refusal('archivé')),
      ];
      gate.completeError(
        FirebaseException(plugin: 'firestore', code: 'permission-denied'),
      );
      await Future.wait(checks);
    });

    for (final (name, who) in [
      ('caissier', member(Role.caissier)),
      (
        'Chargé sans ce livre',
        member(Role.chargeFinances, books: const ['b2']),
      ),
    ]) {
      test('$name : rien n’est écrit', () async {
        await expectLater(
          repo.saveGoal(ws, who, goal()),
          throwsA(isA<OperationException>()),
        );
        await expectLater(
          repo.moveGoal(ws, who, goal(), 5),
          throwsA(isA<OperationException>()),
        );
        expect([...await all(goals), ...await all(moves)], isEmpty);
      });
    }

    for (final (name, bad, part) in [
      ('sans nom', goal(name: '  '), 'nom'),
      ('nom trop long', goal(name: 'x' * (maxGoalNameLength + 1)), 'nom'),
      ('cible nulle', goal(targetCents: 0), 'zéro'),
      ('cible énorme', goal(targetCents: maxAmountCents + 1), 'maximum'),
      ('échéance hors minuit', goal(dueMs: 5), 'échéance'),
    ]) {
      test('objectif refusé : $name', () async {
        await expectLater(repo.saveGoal(ws, fin, bad), refusal(part));
        expect(await all(goals), isEmpty);
      });
    }

    for (final (name, g, cents, part) in [
      ('nul', goal(), 0, 'zéro'),
      ('énorme', goal(), maxAmountCents + 1, 'maximum'),
      ('objectif archivé', goal(archived: true), 5, 'archivé'),
    ]) {
      test('apport refusé : $name', () async {
        await expectLater(repo.moveGoal(ws, fin, g, cents), refusal(part));
        expect(await all(moves), isEmpty);
      });
    }
  });
}
