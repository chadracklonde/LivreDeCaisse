import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:livre_de_caisse/data/audit_log.dart';
import 'package:livre_de_caisse/data/closure_repository.dart';
import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/data/operation_repository.dart';
import 'package:livre_de_caisse/data/outbox.dart';
import 'package:livre_de_caisse/data/pending_writes.dart';
import 'package:livre_de_caisse/domain/book.dart';
import 'package:livre_de_caisse/domain/closure.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/role.dart';

import '../helpers/gated_firestore.dart';
import '../helpers/scripted_firestore.dart';

const _ws = 'w1';
const _root = 'workspaces/$_ws';

Member _m(
  String uid,
  Role role, {
  MemberStatus status = MemberStatus.active,
  DateTime? from,
  DateTime? until,
  List<String> books = const ['b1'],
}) => Member(
  uid: uid,
  displayName: 'Nom $uid',
  email: '$uid@radio.cd',
  role: role,
  status: status,
  interimFrom: from,
  interimUntil: until,
  bookIds: books,
);

final _dir = _m('dir', Role.directeur, books: const []);
final _fin = _m('fin', Role.chargeFinances);
final _cai = _m('cai', Role.caissier);
final _late = _m(
  'int',
  Role.caissierInterim,
  from: DateTime.now().subtract(const Duration(days: 2)),
  until: DateTime.now().subtract(const Duration(days: 1)),
);

Book _book({
  String id = 'b1',
  bool archived = false,
  int usd = 10000,
  int cdf = 20000,
}) => Book(
  id: id,
  name: 'Caisse',
  type: BookType.caisseEspeces,
  color: 1,
  archived: archived,
  openingUsdCents: usd,
  openingCdfCents: cdf,
  balanceUsdCents: usd,
  balanceCdfCents: cdf,
  createdAt: DateTime.utc(2026, 1, 1),
);

Matcher _refused([String text = '']) => throwsA(
  isA<OperationException>().having(
    (e) => e.messageFr,
    'messageFr',
    allOf(isNotEmpty, contains(text)),
  ),
);

String _plain(String s) => s.replaceAll(RegExp('[\u00a0\u202f]'), ' ');

FirebaseException _error(String code) =>
    FirebaseException(plugin: 'cloud_firestore', code: code);

/// Attend que tout ce qui ne dépend pas du serveur soit fait.
Future<void> _settle() async {
  for (var i = 0; i < 20; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

/// Dépôt dont le test dicte la vérification auprès du serveur.
class _Checked extends ClosureRepository {
  _Checked(super.db, super.audit, super.pending, [super.outbox]);

  Future<bool> Function()? check;

  @override
  Future<bool> existsOnServer(String ws, String bookId, String id) =>
      check?.call() ?? super.existsOnServer(ws, bookId, id);
}

void main() {
  late SharedPreferences prefs;
  late GatedFirestore db;
  late Outbox box;
  late PendingWrites pending;
  late _Checked repo;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    db = GatedFirestore();
    await db.doc('$_root/books/b1').set(_book().toCreateMap(lastAuditId: 'a0'));
    box = Outbox(prefs);
    pending = PendingWrites();
    repo = _Checked(db, AuditLog(db), pending, box);
  });

  Future<Map<String, dynamic>> doc(String path) async =>
      (await db.doc('$_root/$path').get()).data()!;

  Future<Closure> stored(String id) async =>
      Closure.fromMap('b1', id, await doc('books/b1/closures/$id'));

  Future<int> audits() async =>
      (await db.collection('$_root/audit').get()).size;

  /// 95 $ comptés pour 100 $ attendus ; 250 FC pour 200 FC.
  Future<String> submit({
    Member? by,
    Book? book,
    int usd = 9500,
    int cdf = 25000,
    Map<int, int> billsUsd = const {50: 1, 20: 2, 5: 1, 1: 0},
    Map<int, int> billsCdf = const {},
    String note = ' Manque ',
    void Function()? onSent,
  }) => repo.submit(
    _ws,
    by ?? _cai,
    book: book ?? _book(),
    countedUsdCents: usd,
    countedCdfCents: cdf,
    billsUsd: billsUsd,
    billsCdf: billsCdf,
    note: note,
    onSent: onSent,
  );

  group('étapes', () {
    test('soumission : écart dans les deux devises, livre intact, sans '
        'audit', () async {
      final book = await doc('books/b1');
      final id = await submit();
      final c = await stored(id);
      expect((c.expectedUsdCents, c.expectedCdfCents), (10000, 20000));
      expect((c.gapUsdCents, c.gapCdfCents), (-500, 5000));
      expect(await doc('books/b1/closures/$id'), {
        'expectedUsdCents': 10000,
        'expectedCdfCents': 20000,
        'countedUsdCents': 9500,
        'countedCdfCents': 25000,
        'billsUsd': {'50': 1, '20': 2, '5': 1},
        'billsCdf': <String, Object?>{},
        'note': 'Manque',
        'status': 'submitted',
        'submittedByUid': 'cai',
        'submittedByName': 'Nom cai',
        'submittedAsInterim': false,
        'submittedAtMs': isA<int>(),
        'validatedByUid': null,
        'validatedByName': null,
        'validatedAtMs': null,
        'validatedBalanceUsdCents': null,
        'validatedBalanceCdfCents': null,
        'lastAuditId': null,
        'rev': 1,
      });
      expect(await doc('books/b1'), book);
      expect(await audits(), 0);
      expect([...box.pending, ...box.refused], isEmpty);
      expect(pending.current, 0);
    });

    test('un intérimaire en période est noté comme tel', () async {
      final now = DateTime.now();
      final id = await submit(
        by: _m(
          'int',
          Role.caissierInterim,
          from: now.subtract(const Duration(days: 1)),
          until: now.add(const Duration(days: 1)),
        ),
      );
      expect((await stored(id)).submittedAsInterim, isTrue);
    });

    test('validation : note le solde du moment, livre intact, audit', () async {
      final id = await submit();
      final book = await doc('books/b1');
      // Le solde a bougé depuis la soumission.
      await repo.validate(
        _ws,
        _fin,
        await stored(id),
        book: _book(usd: 9000, cdf: 25000),
      );
      final c = await stored(id);
      expect(c.status, ClosureStatus.validated);
      expect((c.validatedByUid, c.validatedByName), ('fin', 'Nom fin'));
      expect(c.validatedAtMs, isNotNull);
      expect(
        (c.validatedBalanceUsdCents, c.validatedBalanceCdfCents),
        (9000, 25000),
      );
      expect((c.expectedUsdCents, c.rev), (10000, 2));
      expect(await doc('books/b1'), book);
      final entry = await doc('audit/${c.lastAuditId}');
      expect(entry['action'], 'closureValidated');
      expect(
        (entry['bookId'], entry['targetId'], entry['uid']),
        ('b1', id, 'fin'),
      );
      expect(
        _plain(entry['detail'] as String),
        'Clôture validée : 95,00 \$ et 250 FC comptés ; '
        'attendu déclaré : 100,00 \$ et 200 FC ; '
        'écart avec le solde : + 5,00 \$ (excédent) et aucun ; '
        'soumise par Nom cai',
      );
    });

    test('suppression : le document reste, avec audit', () async {
      final id = await submit();
      await repo.delete(_ws, _fin, await stored(id));
      final c = await stored(id);
      expect((c.status, c.rev), (ClosureStatus.deleted, 2));
      expect(c.validatedByUid, isNull);
      final entry = await doc('audit/${c.lastAuditId}');
      expect((entry['action'], entry['targetId']), ('closureDeleted', id));
    });
  });

  group('refus avant toute écriture', () {
    Future<void> untouched(
      Future<void> Function() action, [
      String t = '',
    ]) async {
      final before = await db.collection('$_root/books/b1/closures').get();
      final count = await audits();
      await expectLater(action(), _refused(t));
      final after = await db.collection('$_root/books/b1/closures').get();
      expect(
        [for (final d in after.docs) d.data()],
        [for (final d in before.docs) d.data()],
      );
      expect(await audits(), count);
      expect([...box.pending, ...box.refused], isEmpty);
      expect(pending.current, 0);
    }

    test('soumission : droits, livre et valeurs', () async {
      await untouched(() => submit(by: _late), 'intérim');
      await untouched(
        () =>
            submit(by: _m('rev', Role.caissier, status: MemberStatus.revoked)),
        'droit',
      );
      await untouched(
        () => submit(by: _m('x', Role.caissier, books: const ['b2'])),
        'accès',
      );
      await untouched(() => submit(book: _book(archived: true)), 'archivé');
      await untouched(() => submit(cdf: -1), 'compté');
      await untouched(() => submit(cdf: maxAmountCents + 1), 'compté');
      await untouched(() => submit(usd: 9600), 'correspond');
      await untouched(() => submit(billsCdf: const {25: 1000}), 'billets');
      await untouched(() => submit(billsUsd: const {50: 2, 5: -1}), 'billets');
      await untouched(
        () => submit(usd: 10000100, billsUsd: const {1: maxBillCount + 1}),
        'billets',
      );
      await untouched(() => submit(note: 'x' * 501), 'note');
    });

    test('validation : rôle, auteur, livre et statut', () async {
      Future<void> validate(Member by, Closure c, {Book? book}) =>
          repo.validate(_ws, by, c, book: book ?? _book());
      final c = await stored(await submit());
      await untouched(() => validate(_cai, c), 'Seuls');
      await untouched(
        () => validate(_m('f', Role.chargeFinances, books: const ['b2']), c),
        'accès',
      );
      await untouched(() => validate(_fin, c, book: _book(id: 'b2')), 'autre');

      final own = await stored(await submit(by: _fin));
      await untouched(() => validate(_fin, own), 'autre responsable');
      await validate(_m('fin2', Role.chargeFinances), own);
      await validate(_dir, await stored(await submit(by: _dir)));

      await validate(_fin, c);
      final done = await stored(c.id);
      await untouched(() => validate(_dir, done), 'déjà validée');
      await untouched(() => repo.delete(_ws, _dir, done), 'déjà validée');
    });

    test('suppression : rôle et statut', () async {
      final c = await stored(await submit());
      await untouched(() => repo.delete(_ws, _cai, c), 'Seuls');
      await repo.delete(_ws, _dir, c);
      final gone = await stored(c.id);
      await untouched(() => repo.delete(_ws, _dir, gone), 'supprimée');
      await untouched(
        () => repo.validate(_ws, _dir, gone, book: _book()),
        'supprimée',
      );
    });
  });

  group('file durable', () {
    test('hors ligne : en file avant l\'envoi, sans aucune lecture', () async {
      final offline = ScriptedFirestore()..getHangs = true;
      final queued = ClosureRepository(
        offline,
        AuditLog(offline),
        pending,
        box,
      );
      final order = <String>[];
      unawaited(
        queued.submit(
          _ws,
          _cai,
          book: _book(),
          countedUsdCents: 9500,
          countedCdfCents: 0,
          onSent: () => order.add(
            '${box.pending.length} en file, ${offline.commits.length} lot',
          ),
        ),
      );
      await _settle();
      expect(order, ['1 en file, 1 lot']);
      expect(offline.gets, isEmpty);
      expect(offline.commits.single.single, startsWith('$_root/books/b1/clo'));
      expect(pending.current, 1);
      final e = box.pending.single;
      expect(
        (e.byUid, e.bookId, e.bookName, e.closure),
        ('cai', 'b1', 'Caisse', true),
      );
      expect(_plain(e.label), 'Clôture : 95,00 \$ et 0 FC comptés');
      // Relue au redémarrage, c'est toujours une clôture.
      expect(Outbox(prefs).pending.single.closure, isTrue);
    });

    test('refusée par le serveur : rangée dans les refus', () async {
      db.gate = Completer<void>()..future.ignore();
      final check = expectLater(submit(), _refused('Clôture refusée'));
      await _settle();
      db.gate!.completeError(_error('permission-denied'));
      await check;
      expect(box.pending, isEmpty);
      expect(box.refused.single.closure, isTrue);
      expect(pending.current, 0);
    });

    test('refusée mais déjà sur le serveur : enregistrée', () async {
      repo.check = () async => true;
      db.gate = Completer<void>()..future.ignore();
      final done = submit();
      await _settle();
      db.gate!.completeError(_error('permission-denied'));
      await done;
      expect([...box.pending, ...box.refused], isEmpty);
    });

    test('réponse perdue : non confirmée, elle reste en file', () async {
      db.gate = Completer<void>()..future.ignore();
      final check = expectLater(
        submit(),
        throwsA(isA<OperationUnconfirmedException>()),
      );
      await _settle();
      db.gate!.completeError(_error('unavailable'));
      await check;
      expect(box.pending, hasLength(1));
      expect(box.refused, isEmpty);
    });

    test('au redémarrage, cherchée parmi les clôtures', () async {
      Future<Outbox> left(String id) async {
        final before = Outbox(prefs);
        await before.add(
          OutboxEntry(
            opId: id,
            bookId: 'b1',
            bookName: 'Caisse',
            label: 'Clôture',
            dateLabel: '21/12/2026',
            firedAtMs: 1,
            byUid: 'cai',
            closure: true,
          ),
        );
        return Outbox(prefs);
      }

      Future<int> judge(Outbox next, {bool known = true}) => next.reconcile(
        waitForPendingWrites: () async {},
        existsOnServer: (_, _) => fail('cherchée parmi les opérations'),
        closureExistsOnServer: known
            ? (b, id) => repo.existsOnServer(_ws, b, id)
            : null,
        byUid: 'cai',
        stillSignedIn: () => true,
      );

      final accepted = await left(await submit());
      expect(await judge(accepted, known: false), 0);
      expect(accepted.pending, hasLength(1));
      expect(await judge(accepted), 0);
      expect([...accepted.pending, ...accepted.refused], isEmpty);

      final lost = await left('perdue');
      expect(await judge(lost), 1);
      expect(lost.refused.single.closure, isTrue);
    });

    test('validation refusée : message clair, clôture inchangée', () async {
      final c = await stored(await submit());
      db.gate = Completer<void>()..future.ignore();
      final check = expectLater(
        repo.validate(_ws, _fin, c, book: _book()),
        _refused('le solde du livre a bougé'),
      );
      await _settle();
      expect(pending.current, 1);
      db.gate!.completeError(_error('permission-denied'));
      await check;
      db.gate = null;
      expect(pending.current, 0);
      expect((await stored(c.id)).status, ClosureStatus.submitted);
      // Le refus reste signalé, même si l'écran a été quitté.
      expect(box.pending, isEmpty);
      expect(box.refused.single.change, isNotNull);
    });
  });

  group('lecture', () {
    test(
      'de la plus récente à la plus ancienne, illisibles comptées',
      () async {
        final base = await stored(await submit());
        final col = db.collection('$_root/books/b1/closures');
        await col.doc(base.id).delete();
        for (final (id, at) in [('c1', 1), ('c3', 3), ('c2', 2)]) {
          await col.doc(id).set({...base.toMap(), 'submittedAtMs': at});
        }
        await col.doc('bad').set({
          ...base.toMap(),
          'submittedAtMs': 4,
          'status': 'autre',
        });
        await col.doc('bills').set({
          ...base.toMap(),
          'submittedAtMs': 5,
          'billsUsd': {'gros': 1},
        });
        final all = await repo.watchForBook(_ws, 'b1').first;
        expect([for (final c in all.value) c.id], ['c3', 'c2', 'c1']);
        expect(all.skipped, 2);
        final page = await repo.watchForBook(_ws, 'b1', limit: 3).first;
        expect([for (final c in page.value) c.id], ['c3']);
        expect(page.skipped, 2);
      },
    );

    test('à valider : les soumises seulement, au plus [limit]', () async {
      final base = await stored(await submit());
      final col = db.collection('$_root/books/b1/closures');
      await col.doc(base.id).delete();
      for (final (id, at, status) in [
        ('c1', 1, 'submitted'),
        ('c2', 2, 'validated'),
        ('c3', 3, 'submitted'),
        ('c4', 4, 'deleted'),
      ]) {
        await col.doc(id).set({
          ...base.toMap(),
          'submittedAtMs': at,
          'status': status,
        });
      }
      await col.doc('bad').set({...base.toMap(), 'rev': 'x'});
      final all = await repo.watchSubmitted(_ws, 'b1').first;
      expect([for (final c in all.value) c.id], ['c3', 'c1']);
      expect((all.skipped, all.fromCache), (1, false));
      final one = await repo.watchSubmitted(_ws, 'b1', limit: 1).first;
      expect(one.value.length + one.skipped, 1);

      // Validée ailleurs, elle sort de la liste.
      await col.doc('c3').update({'status': 'validated'});
      final after = await repo.watchSubmitted(_ws, 'b1').first;
      expect([for (final c in after.value) c.id], ['c1']);
    });

    test('dit si la liste vient du cache', () async {
      final scripted = ScriptedFirestore();
      final seen = <Loaded<List<Closure>>>[];
      final sub = ClosureRepository(
        scripted,
        AuditLog(scripted),
        PendingWrites(),
      ).watchForBook(_ws, 'b1').listen(seen.add);
      const path = '$_root/books/b1/closures';
      scripted.emitQuery(path, const {}, cache: true);
      scripted.emitQuery(path, const {});
      await _settle();
      expect([for (final l in seen) l.fromCache], [true, false]);
      await sub.cancel();
    });
  });
}
