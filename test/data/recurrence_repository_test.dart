import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/data/audit_log.dart';
import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/data/operation_repository.dart';
import 'package:livre_de_caisse/data/outbox.dart';
import 'package:livre_de_caisse/data/pending_writes.dart';
import 'package:livre_de_caisse/data/recurrence_repository.dart';
import 'package:livre_de_caisse/domain/book.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/operation.dart';
import 'package:livre_de_caisse/domain/recurrence.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/gated_firestore.dart';
import '../helpers/planning_screens.dart' show dayMs, recurrence;
import '../helpers/receipt_screens.dart' show member, plain, root, ws;
import '../helpers/recording_firestore.dart';
import '../helpers/scripted_firestore.dart';

const _b = '$root/books/b1';
const _rec = '$_b/recurrences/r1';

Book _book({bool archived = false}) => Book(
  id: 'b1',
  name: 'Caisse',
  type: BookType.caisseEspeces,
  color: 1,
  archived: archived,
  openingUsdCents: 100000,
  openingCdfCents: 0,
  balanceUsdCents: 100000,
  balanceCdfCents: 0,
  createdAt: DateTime.utc(2026),
);

Object _denied() =>
    FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied');

Matcher _refusal(String part) => throwsA(
  isA<OperationException>().having(
    (e) => plain(e.messageFr),
    'motif',
    contains(part),
  ),
);

Future<void> _settle() async {
  for (var i = 0; i < 10; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  final fin = member(Role.chargeFinances);
  final now = DateTime.utc(2026, 12, 22, 12);
  late SharedPreferences prefs;
  late FirebaseFirestore db;
  late GatedFirestore gated;
  late Outbox box;
  late PendingWrites pending;
  late RecurrenceRepository repo;

  Future<void> build(FirebaseFirestore base) async {
    db = base;
    await db.doc(_b).set(_book().toCreateMap(lastAuditId: 'a0'));
    box = Outbox(prefs);
    pending = PendingWrites();
    repo = RecurrenceRepository(
      db,
      pending,
      operations: OperationRepository(db, AuditLog(db), outbox: box),
      now: () => now,
    );
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    await build(gated = GatedFirestore());
  });

  Future<void> put(Recurrence r) =>
      db.doc('$_b/recurrences/${r.id}').set(r.toMap());

  Future<Map<String, dynamic>> raw(String path) async =>
      (await db.doc(path).get()).data()!;

  Future<int> count(String path) async =>
      (await db.collection(path).get()).size;

  Future<OccurrenceOutcome> validate(
    Recurrence r, {
    Member? by,
    Book? book,
    int amountCents = 12000,
    int rateX100 = 284550,
    void Function()? onSent,
  }) => repo.validate(
    ws,
    by ?? fin,
    r,
    book: book ?? _book(),
    amountCents: amountCents,
    rateX100: rateX100,
    date: DateTime(2026, 12, 22, 15, 30),
    onSent: onSent,
  );

  /// La même échéance, enregistrée par [uid] à [at] : trois documents.
  Future<void> recordedBy(
    String uid,
    DateTime at, {
    OpStatus status = OpStatus.active,
  }) async {
    await db
        .doc('$_b/operations/rec_r1_0')
        .set(
          Operation(
            id: 'rec_r1_0',
            bookId: 'b1',
            kind: OpKind.sortie,
            title: 'Loyer du studio',
            currency: Currency.usd,
            amountCents: 12000,
            rateX100: 284550,
            date: DateTime.utc(2026, 12, 22),
            categoryId: 'loyerLocaux',
            note: 'Échéance du 30/09/2026',
            status: status,
            createdByUid: uid,
            createdByName: 'Bola',
            createdAt: at,
            createdAsInterim: false,
            updatedAt: null,
            lastAuditId: null,
            hasAttachment: false,
            rev: 1,
            transferId: null,
            toCurrency: null,
            toAmountCents: null,
          ).toMap(),
        );
    await db.doc(_b).update({'balanceUsdCents': 88000});
    await db.doc(_rec).update({'nextIndex': 1, 'rev': 2});
  }

  group('valider', () {
    test('un lot de trois documents, note terminée par l’échéance', () async {
      final recording = RecordingFirestore();
      await build(recording);
      await put(recurrence(note: 'Bailleur', startMs: dayMs(2026, 1, 31)));
      var sent = 0;
      final outcome = await validate(
        recurrence(note: 'Bailleur', startMs: dayMs(2026, 1, 31)),
        amountCents: 12550,
        onSent: () => sent++,
      );
      expect(outcome, OccurrenceOutcome.recorded);
      expect(sent, 1);
      expect([
        for (final w in recording.batches.single) w['path'],
      ], unorderedEquals(['$_b/operations/rec_r1_0', _b, _rec]));
      final o = Operation.fromMap(
        'b1',
        'rec_r1_0',
        await raw('$_b/operations/rec_r1_0'),
      );
      expect((o.title, o.kind), ('Loyer du studio', OpKind.sortie));
      expect((o.amountCents, o.currency), (12550, Currency.usd));
      expect((o.categoryId, o.rateX100), ('loyerLocaux', 284550));
      expect(o.date, DateTime.utc(2026, 12, 22));
      expect(o.note, 'Bailleur\nÉchéance du 31/01/2026');
      expect(o.createdByUid, fin.uid);
      final b = await raw(_b);
      expect((b['balanceUsdCents'], b['lastOpId']), (87450, 'rec_r1_0'));
      final r = await raw(_rec);
      expect((r['nextIndex'], r['rev'], r['amountCents']), (1, 2, 12000));
      expect((r['updatedByUid'], r['updatedByName']), (fin.uid, 'Awa'));
      expect(r['updatedAt'], now.millisecondsSinceEpoch);
      expect(box.pending, isEmpty);
      expect(await count('$root/audit'), 0);
    });

    test('déjà enregistrée par un autre appareil : pas d’erreur, une seule '
        'opération, un seul mouvement', () async {
      await put(recurrence());
      gated.gate = Completer<void>();
      final result = validate(recurrence());
      await _settle();
      expect(box.pending.single.opId, 'rec_r1_0');
      await recordedBy('dir', now.subtract(const Duration(hours: 1)));
      gated.gate!.completeError(_denied());
      expect(await result, OccurrenceOutcome.alreadyRecorded);
      expect(box.pending, isEmpty);
      expect(box.refused, isEmpty);
      expect(await count('$_b/operations'), 1);
      expect((await raw(_b))['balanceUsdCents'], 88000);
      expect((await raw(_rec))['nextIndex'], 1);
    });

    test('la même personne sur un autre appareil : déjà enregistrée ; le même '
        'envoi, confirmation perdue : enregistrée', () async {
      for (final (at, outcome) in [
        (
          now.subtract(const Duration(minutes: 1)),
          OccurrenceOutcome.alreadyRecorded,
        ),
        (now, OccurrenceOutcome.recorded),
      ]) {
        await build(gated = GatedFirestore());
        await put(recurrence());
        gated.gate = Completer<void>();
        final result = validate(recurrence());
        await _settle();
        await recordedBy(fin.uid, at);
        gated.gate!.completeError(_denied());
        expect(await result, outcome);
      }
    });

    test('enregistrée puis supprimée par un collègue : dit à part', () async {
      await put(recurrence());
      gated.gate = Completer<void>();
      final result = validate(recurrence());
      await _settle();
      await recordedBy('dir', now, status: OpStatus.deleted);
      gated.gate!.completeError(_denied());
      expect(await result, OccurrenceOutcome.alreadyDeleted);
      expect(box.pending, isEmpty);
    });

    test('récurrence changée, opération absente : refusée et gardée ; '
        'revalidée, le refus disparaît', () async {
      await put(recurrence());
      gated.gate = Completer<void>();
      final result = validate(recurrence());
      final refused = expectLater(
        result,
        _refusal('la récurrence a changé entre-temps'),
      );
      await _settle();
      gated.gate!.completeError(_denied());
      await refused;
      expect(box.pending, isEmpty);
      final e = box.refused.single;
      expect(plain(e.label), 'Sortie « Loyer du studio » de 120,00 \$');
      expect(e.details, contains('Échéance du 30/09/2026'));
      expect((await raw(_b))['balanceUsdCents'], 100000);

      gated.gate = null;
      await put(recurrence(rev: 2));
      expect(await validate(recurrence(rev: 2)), OccurrenceOutcome.recorded);
      expect(box.refused, isEmpty);
      expect(Outbox(prefs).refused, isEmpty);
      expect((await raw(_b))['balanceUsdCents'], 88000);
    });

    test('serveur muet après l’échec : ni enregistrée, ni refusée', () async {
      await put(recurrence());
      gated.gate = Completer<void>();
      final result = validate(recurrence());
      final unknown = expectLater(
        result,
        throwsA(isA<OperationUnconfirmedException>()),
      );
      await _settle();
      gated.gate!.completeError(
        FirebaseException(plugin: 'cloud_firestore', code: 'unavailable'),
      );
      await unknown;
      expect(box.pending.single.opId, 'rec_r1_0');
      expect(box.refused, isEmpty);
    });

    test('double appui : le second est arrêté, le premier reste en '
        'file', () async {
      await put(recurrence());
      gated.gate = Completer<void>();
      final first = validate(recurrence());
      await _settle();
      await expectLater(
        validate(recurrence()),
        _refusal('déjà en cours d\'envoi'),
      );
      expect(box.pending, hasLength(1));
      gated.gate!.complete();
      expect(await first, OccurrenceOutcome.recorded);
      expect((await raw(_b))['balanceUsdCents'], 88000);
    });

    test('après l’effacement des données locales, rien ne reste '
        'bloqué', () async {
      await put(recurrence());
      gated.gate = Completer<void>();
      unawaited(validate(recurrence()));
      await _settle();
      repo.forgetSending();
      gated.gate = null;
      expect(await validate(recurrence()), OccurrenceOutcome.recorded);
    });

    test('contrôles : rien d’écrit', () async {
      await put(recurrence());
      for (final (attempt, part) in [
        (() => validate(recurrence(active: false)), 'suspendue'),
        (
          () => validate(recurrence(startMs: dayMs(2026, 12, 23))),
          'Aucune échéance',
        ),
        (() => validate(recurrence(), amountCents: 0), 'supérieur à zéro'),
        (() => validate(recurrence(), rateX100: 0), 'taux'),
        (() => validate(recurrence(), book: _book(archived: true)), 'archivé'),
        (() => validate(recurrence(), by: member(Role.caissier)), 'Directeur'),
        (
          () => validate(
            recurrence(),
            by: member(Role.chargeFinances, books: const ['b2']),
          ),
          'pas accès',
        ),
      ]) {
        await expectLater(attempt(), _refusal(part));
      }
      expect(await count('$_b/operations'), 0);
      expect(box.pending, isEmpty);
      expect((await raw(_rec))['nextIndex'], 0);
    });
  });

  group('passer', () {
    test('rang suivant, sans opération ni mouvement', () async {
      await put(recurrence(nextIndex: 2, rev: 5));
      await repo.skip(ws, fin, recurrence(nextIndex: 2, rev: 5));
      final r = await raw(_rec);
      expect((r['nextIndex'], r['rev'], r['active']), (3, 6, true));
      expect(await count('$_b/operations'), 0);
      expect((await raw(_b))['balanceUsdCents'], 100000);
    });

    test('refus : dit que la récurrence a pu changer', () async {
      await put(recurrence());
      gated.gate = Completer<void>()..future.ignore();
      final result = expectLater(
        repo.skip(ws, fin, recurrence()),
        _refusal('a changé entre-temps'),
      );
      gated.gate!.completeError(_denied());
      await result;
    });
  });

  group('enregistrer', () {
    test('nouvelle : rang 0, active, première révision, au nom de '
        'l’auteur', () async {
      final id = await repo.save(
        ws,
        fin,
        recurrence(id: '', title: ' Loyer ', nextIndex: 4, rev: 9),
      );
      final r = Recurrence.fromMap('b1', id, await raw('$_b/recurrences/$id'));
      expect((r.title, r.nextIndex, r.rev, r.active), ('Loyer', 0, 1, true));
      expect((r.updatedByUid, r.updatedByName), (fin.uid, 'Awa'));
    });

    test('correction : seuls les champs changés, jamais le rang', () async {
      final recording = RecordingFirestore();
      await build(recording);
      await put(recurrence());
      await repo.save(ws, fin, recurrence(title: 'Bail'), before: recurrence());
      final data = recording.batches.single.single['data']! as Map;
      expect(
        data.keys,
        unorderedEquals([
          'title',
          'rev',
          'updatedByUid',
          'updatedByName',
          'updatedAt',
        ]),
      );
      expect(data['rev'], 2);
      await repo.save(ws, fin, recurrence(), before: recurrence());
      expect(recording.batches, hasLength(1));
    });

    test('départ et fréquence figés dès la première échéance '
        'traitée', () async {
      final before = recurrence(nextIndex: 1);
      for (final after in [
        recurrence(nextIndex: 1, startMs: dayMs(2026, 10, 1)),
        recurrence(nextIndex: 1, frequency: Frequency.weekly),
      ]) {
        await expectLater(
          repo.save(ws, fin, after, before: before),
          _refusal('ne changent plus'),
        );
      }
    });

    test('valeurs hors bornes et droits : refusés', () async {
      for (final (r, part) in [
        (recurrence(title: ' '), 'titre'),
        (recurrence(title: 't' * 121), '120'),
        (recurrence(note: 'n' * 501), '500'),
        (recurrence(amountCents: 0), 'supérieur à zéro'),
        (recurrence(amountCents: maxAmountCents + 1), 'maximum'),
        (recurrence(startMs: 5), 'date'),
        (recurrence(kind: OpKind.change), 'entrée ou une sortie'),
      ]) {
        await expectLater(repo.save(ws, fin, r), _refusal(part));
      }
      await expectLater(
        repo.save(ws, member(Role.caissier), recurrence()),
        _refusal('Directeur'),
      );
      expect(await count('$_b/recurrences'), 0);
    });
  });

  test('suspendre et reprendre ; sans changement, rien', () async {
    await put(recurrence());
    await repo.setActive(ws, fin, recurrence(), false);
    var r = await raw(_rec);
    expect((r['active'], r['rev'], r['nextIndex']), (false, 2, 0));
    await repo.setActive(ws, fin, recurrence(active: false, rev: 2), false);
    expect((await raw(_rec))['rev'], 2);
    await repo.setActive(ws, fin, recurrence(active: false, rev: 2), true);
    r = await raw(_rec);
    expect((r['active'], r['rev']), (true, 3));
  });

  test('supprimer : les opérations restent', () async {
    await put(recurrence());
    await validate(recurrence());
    await repo.delete(ws, fin, recurrence(nextIndex: 1, rev: 2));
    expect(await count('$_b/recurrences'), 0);
    expect(await count('$_b/operations'), 1);
  });

  group('correction pas encore confirmée : aucune validation', () {
    for (final (name, write) in <(String, Future<Object?> Function())>[
      (
        'correction',
        () =>
            repo.save(ws, fin, recurrence(title: 'Bail'), before: recurrence()),
      ),
      ('suspension', () => repo.setActive(ws, fin, recurrence(), false)),
      (
        'reprise',
        () => repo.setActive(ws, fin, recurrence(active: false), true),
      ),
    ]) {
      test('$name en cours : refusée ici, permise ensuite', () async {
        await put(recurrence());
        final gate = gated.gate = Completer<void>();
        final sent = write();
        final edited = recurrence(rev: 2);
        expect(repo.awaitsServer(ws, edited), isTrue);
        await expectLater(validate(edited), _refusal('dernière modification'));
        expect(box.pending, isEmpty);
        gate.complete();
        await sent;
        expect(repo.awaitsServer(ws, edited), isFalse);
      });
    }

    test('refusée : la validation redevient possible', () async {
      await put(recurrence());
      final gate = gated.gate = Completer<void>();
      final sent = expectLater(
        repo.setActive(ws, fin, recurrence(), false),
        _refusal('entre-temps'),
      );
      gate.completeError(_denied());
      await sent;
      expect(repo.awaitsServer(ws, recurrence()), isFalse);
    });

    test('passer et valider à la suite restent permis', () async {
      await put(recurrence());
      gated.gate = Completer<void>();
      unawaited(repo.skip(ws, fin, recurrence()));
      final next = recurrence(nextIndex: 1, rev: 2);
      expect(repo.awaitsServer(ws, next), isFalse);
      unawaited(validate(next));
      await _settle();
      expect(box.pending.single.opId, 'rec_r1_1');
    });

    group('d’après le document en attente, même après un redémarrage', () {
      late ScriptedFirestore scripted;
      late RecurrenceRepository watched;

      setUp(() {
        scripted = ScriptedFirestore();
        watched = RecurrenceRepository(
          scripted,
          PendingWrites(),
          operations: OperationRepository(scripted, AuditLog(scripted)),
          now: () => now,
        );
        final sub = watched.watch(ws, 'b1').listen((_) {});
        addTearDown(sub.cancel);
      });

      Future<bool> after(Recurrence r, {bool pending = true}) async {
        scripted.emitQuery('$_b/recurrences', {
          'r1': r.toMap(),
        }, pending: pending);
        await _settle();
        return watched.awaitsServer(ws, r);
      }

      test('correction laissée par l’exécution précédente : refusée jusqu’à '
          'la réponse', () async {
        final edited = recurrence(nextIndex: 3, rev: 5);
        expect(await after(edited), isTrue);
        await expectLater(
          watched.validate(
            ws,
            fin,
            recurrence(rev: 2),
            book: _book(),
            amountCents: 12000,
            rateX100: 284550,
            date: now,
          ),
          _refusal('dernière modification'),
        );
        expect(scripted.commits, isEmpty);
        expect(await after(edited, pending: false), isFalse);
      });

      test('correction puis échéance passée : toujours refusée', () async {
        expect(await after(recurrence(), pending: false), isFalse);
        expect(await after(recurrence(rev: 2)), isTrue);
        expect(await after(recurrence(nextIndex: 1, rev: 3)), isTrue);
      });

      test('seulement des échéances traitées : permise', () async {
        // Jamais corrigée : autant de révisions que d'échéances, plus une.
        expect(await after(recurrence(nextIndex: 2, rev: 3)), isFalse);
        // Déjà corrigée et confirmée avant.
        expect(
          await after(recurrence(nextIndex: 2, rev: 6), pending: false),
          isFalse,
        );
        expect(await after(recurrence(nextIndex: 4, rev: 8)), isFalse);
      });

      test('données locales effacées : oublié', () async {
        expect(await after(recurrence(rev: 2)), isTrue);
        watched.forgetSending();
        expect(watched.awaitsServer(ws, recurrence(rev: 2)), isFalse);
      });
    });
  });

  group('jugée après un redémarrage', () {
    /// La validation de Awa est restée sans réponse, l'application fermée.
    Future<Outbox> left() async {
      await put(recurrence());
      gated.gate = Completer<void>();
      unawaited(validate(recurrence(), amountCents: 12550));
      await _settle();
      return Outbox(prefs);
    }

    Future<int> judge(Outbox restarted) => restarted.reconcile(
      waitForPendingWrites: () async {},
      existsOnServer: (_, _) => fail('l’identifiant ne suffit pas'),
      occurrenceOnServer: (e) => repo.findOccurrence(ws, e),
      byUid: fin.uid,
      stillSignedIn: () => true,
    );

    for (final (name, mine) in [
      ('un collègue', false),
      ('la même personne ailleurs', true),
    ]) {
      test('enregistrée par $name : à vérifier, avec les deux '
          'montants', () async {
        final restarted = await left();
        await recordedBy(
          mine ? fin.uid : 'dir',
          now.subtract(const Duration(minutes: 1)),
        );
        expect(await judge(restarted), 1);
        final e = restarted.refused.single;
        expect(e.toVerify, isTrue);
        expect(e.notice, startsWith('Cette échéance était déjà enregistrée.'));
        expect(plain(e.notice!), contains('120,00 \$'));
        expect(plain(e.label), contains('125,50 \$'));
        expect(Outbox(prefs).refused.single.notice, e.notice);
      });
    }

    test('la nôtre : confirmée sans bruit', () async {
      final restarted = await left();
      await recordedBy(fin.uid, now);
      expect(await judge(restarted), 0);
      expect(restarted.pending, isEmpty);
      expect(restarted.refused, isEmpty);
    });

    test('supprimée du livre depuis : dit', () async {
      final restarted = await left();
      await recordedBy('dir', now, status: OpStatus.deleted);
      expect(await judge(restarted), 1);
      expect(restarted.refused.single.notice, contains('puis supprimée'));
    });

    test('absente : refusée', () async {
      final restarted = await left();
      expect(await judge(restarted), 1);
      expect(restarted.refused.single.toVerify, isFalse);
    });

    test('sans moyen de comparer : elle reste en file', () async {
      final restarted = await left();
      await restarted.reconcile(
        waitForPendingWrites: () async {},
        existsOnServer: (_, _) async => true,
        byUid: fin.uid,
        stillSignedIn: () => true,
      );
      expect(restarted.pending, hasLength(1));
    });
  });

  group('suivre', () {
    test('actives d’abord, par échéance ; illisible comptée', () async {
      await put(recurrence(id: 'a', active: false));
      await put(recurrence(id: 'b', nextIndex: 3));
      await put(recurrence(id: 'c', nextIndex: 1));
      await db.doc('$_b/recurrences/x').set({'title': 'abîmée'});
      final l = await repo.watch(ws, 'b1').first;
      expect([for (final r in l.value) r.id], ['c', 'b', 'a']);
      expect(l.skipped, 1);
    });

    test('cache et envoi en attente sont dits', () async {
      final scripted = ScriptedFirestore();
      final watched = RecurrenceRepository(
        scripted,
        PendingWrites(),
        operations: OperationRepository(scripted, AuditLog(scripted)),
      );
      final seen = <Loaded<List<Recurrence>>>[];
      final sub = watched.watch(ws, 'b1').listen(seen.add);
      final docs = {'r1': recurrence().toMap()};
      scripted
        ..emitQuery('$_b/recurrences', docs, cache: true)
        ..emitQuery('$_b/recurrences', docs, pending: true)
        ..emitQuery('$_b/recurrences', docs);
      await _settle();
      expect(
        [for (final l in seen) (l.fromCache, l.pending)],
        [(true, false), (false, true), (false, false)],
      );
      await sub.cancel();
    });
  });
}
