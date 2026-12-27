import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/data/operation_repository.dart';
import 'package:livre_de_caisse/data/pending_writes.dart';
import 'package:livre_de_caisse/data/planning_repository.dart';
import 'package:livre_de_caisse/domain/budget.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/role.dart';

import '../helpers/gated_firestore.dart';
import '../helpers/planning_screens.dart' show budget;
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
}
