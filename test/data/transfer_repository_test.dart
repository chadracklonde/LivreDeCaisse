import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:livre_de_caisse/data/audit_log.dart';
import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/data/operation_repository.dart';
import 'package:livre_de_caisse/data/outbox.dart';
import 'package:livre_de_caisse/data/pending_writes.dart';
import 'package:livre_de_caisse/data/transfer_repository.dart';
import 'package:livre_de_caisse/domain/book.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/domain/transfer.dart';

import '../helpers/checked_operations.dart';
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
  List<String> books = const ['b1', 'b2'],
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
final _src = _m('src', Role.caissier, books: const ['b1']);
final _dst = _m('dst', Role.caissier, books: const ['b2']);

Book _book(String id, String name, {bool archived = false}) => Book(
  id: id,
  name: name,
  type: BookType.caisseEspeces,
  color: 1,
  archived: archived,
  openingUsdCents: 10000,
  openingCdfCents: 20000,
  balanceUsdCents: 10000,
  balanceCdfCents: 20000,
  createdAt: DateTime.utc(2026, 1, 1),
);

final _b1 = _book('b1', 'Caisse');
final _b2 = _book('b2', 'Studio');

Matcher _refused([String text = '']) => throwsA(
  isA<OperationException>().having(
    (e) => e.messageFr,
    'messageFr',
    allOf(isNotEmpty, contains(text)),
  ),
);

String _plain(String s) => s.replaceAll(RegExp('[\u00a0\u202f]'), ' ');

FirebaseException get _denied =>
    FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied');

/// Attend que tout ce qui ne dépend pas du serveur soit fait.
Future<void> _settle() async {
  for (var i = 0; i < 20; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

/// Base dont chaque lot attend sa propre réponse, dans l'ordre des envois.
class _QueuedFirestore extends GatedFirestore {
  final commits = <Completer<void>>[];

  @override
  WriteBatch batch() {
    final answer = Completer<void>();
    gate = answer;
    return _Noted(super.batch(), () => commits.add(answer));
  }
}

class _Noted implements WriteBatch {
  _Noted(this._inner, this._onCommit);

  final WriteBatch _inner;
  final void Function() _onCommit;

  @override
  Future<void> commit() {
    _onCommit();
    return _inner.commit();
  }

  @override
  void delete(DocumentReference document) => _inner.delete(document);

  @override
  void set<T>(DocumentReference<T> document, T data, [SetOptions? options]) =>
      _inner.set<T>(document, data, options);

  @override
  void update<T>(DocumentReference<T> document, T data) =>
      _inner.update<T>(document, data);
}

void main() {
  late SharedPreferences prefs;
  late GatedFirestore db;
  late Outbox box;
  late PendingWrites pending;
  late CheckedOperations ops;
  late TransferRepository repo;

  Future<void> build(GatedFirestore base) async {
    db = base;
    for (final b in [_b1, _b2, _book('b3', 'Autre')]) {
      await db
          .doc('$_root/books/${b.id}')
          .set(b.toCreateMap(lastAuditId: 'a0'));
    }
    box = Outbox(prefs);
    pending = PendingWrites();
    final audit = AuditLog(db);
    ops = CheckedOperations(db, audit, pending: pending, outbox: box);
    repo = TransferRepository(db, audit, pending, box, operations: ops);
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    await build(GatedFirestore());
  });

  Future<Map<String, dynamic>> doc(String path) async =>
      (await db.doc('$_root/$path').get()).data()!;

  /// Soldes [USD, CDF] de b1 puis de b2.
  Future<List<int>> balances() async => [
    for (final id in ['b1', 'b2'])
      for (final key in ['balanceUsdCents', 'balanceCdfCents'])
        (await doc('books/$id'))[key] as int,
  ];

  Future<Transfer> stored(String id) async =>
      Transfer.fromMap(id, await doc('transfers/$id'));

  Future<List<Map<String, dynamic>>> legs(String book) async => [
    for (final d
        in (await db.collection('$_root/books/$book/operations').get()).docs)
      {...d.data(), 'id': d.id},
  ];

  Future<int> inTransit(Currency c) async =>
      inTransitCents((await repo.watchInTransit(_ws, _dir).first).value, c);

  Future<String> send({
    Member? by,
    Book? from,
    Book? to,
    Currency currency = Currency.usd,
    int amountCents = 1000,
    int rateX100 = 280000,
    DateTime? date,
    String note = 'Achat',
  }) => repo.send(
    _ws,
    by ?? _cai,
    from: from ?? _b1,
    to: to ?? _b2,
    currency: currency,
    amountCents: amountCents,
    rateX100: rateX100,
    date: date ?? DateTime(2026, 12, 21, 15, 30),
    note: note,
  );

  Future<void> receive(Transfer t, {Member? by, Book? to}) => repo.receive(
    _ws,
    by ?? _dst,
    t,
    to: to ?? _b2,
    rateX100: 290000,
    date: DateTime(2026, 12, 22, 9),
  );

  Future<void> cancel(Transfer t, {Member? by, Book? from}) => repo.cancel(
    _ws,
    by ?? _fin,
    t,
    from: from ?? _b1,
    rateX100: 290000,
    date: DateTime(2026, 12, 22, 9),
  );

  group('étapes', () {
    test('envoi : le livre source baisse, le montant est en transit', () async {
      final id = await send();
      expect(await balances(), [9000, 20000, 10000, 20000]);
      expect(await inTransit(Currency.usd), 1000);
      expect(await inTransit(Currency.cdf), 0);

      final leg = (await legs('b1')).single;
      final raw = await doc('transfers/$id');
      expect(raw, {
        'fromBookId': 'b1',
        'fromBookName': 'Caisse',
        'toBookId': 'b2',
        'toBookName': 'Studio',
        'currency': 'USD',
        'amountCents': 1000,
        'note': 'Achat',
        'status': 'sent',
        'sentByUid': 'cai',
        'sentByName': 'Nom cai',
        'sentAtMs': isA<int>(),
        'sendOpId': leg['id'],
        'receiveOpId': null,
        'receivedByUid': null,
        'receivedByName': null,
        'receivedAtMs': null,
        'cancelOpId': null,
        'cancelledByUid': null,
        'cancelledByName': null,
        'cancelledAtMs': null,
      });
      expect(leg, containsPair('kind', 'out'));
      expect(leg, containsPair('title', 'Transfert vers Studio'));
      expect(leg, containsPair('categoryId', 'autre'));
      expect(leg, containsPair('rateX100', 280000));
      expect(leg, containsPair('note', 'Achat'));
      expect(leg, containsPair('transferId', id));
      expect(leg, containsPair('hasAttachment', false));
      expect(leg['date'], DateTime.utc(2026, 12, 21).millisecondsSinceEpoch);
      expect((await doc('books/b1'))['lastOpId'], leg['id']);
      expect(await legs('b2'), isEmpty);
      expect(box.pending, isEmpty);
      expect(box.refused, isEmpty);
    });

    test('réception : la somme des deux livres redevient la même', () async {
      final id = await send(currency: Currency.cdf, amountCents: 700);
      expect(await balances(), [10000, 19300, 10000, 20000]);
      await receive(await stored(id));
      expect(await balances(), [10000, 19300, 10000, 20700]);
      expect(await inTransit(Currency.cdf), 0);
      final t = await stored(id);
      final leg = (await legs('b2')).single;
      expect(t.status, TransferStatus.received);
      expect(t.receiveOpId, leg['id']);
      expect(t.receivedByUid, 'dst');
      expect(t.receivedByName, 'Nom dst');
      expect(t.receivedAtMs, isNotNull);
      expect(t.cancelOpId, isNull);
      expect(leg['kind'], 'in');
      expect(leg['title'], 'Transfert depuis Caisse');
      expect(leg['currency'], 'CDF');
      expect(leg['amountCents'], 700);
      expect(leg['rateX100'], 290000);
      expect(leg['transferId'], id);
      expect((await doc('books/b2'))['lastOpId'], leg['id']);
    });

    test(
      'annulation : l\'argent revient, avec une entrée au journal',
      () async {
        final id = await send();
        await cancel(await stored(id));
        expect(await balances(), [10000, 20000, 10000, 20000]);
        expect(await inTransit(Currency.usd), 0);
        final t = await stored(id);
        final leg = (await legs('b1')).singleWhere((l) => l['kind'] == 'in');
        expect(t.status, TransferStatus.cancelled);
        expect(t.cancelOpId, leg['id']);
        expect(t.cancelledByUid, 'fin');
        expect(t.cancelledAtMs, isNotNull);
        expect(leg['title'], 'Annulation du transfert vers Studio');
        final entry = await doc('audit/${leg['id']}');
        expect(entry['action'], 'transferCancelled');
        expect(entry['bookId'], 'b1');
        expect(entry['targetId'], id);
        expect(_plain(entry['detail'] as String), contains('10,00 \$'));
        expect(entry['detail'], contains('« Studio »'));
      },
    );

    test('destination archivée : reste en transit, puis s\'annule', () async {
      final t = await stored(await send());
      final closed = _book('b2', 'Studio', archived: true);
      await expectLater(receive(t, to: closed), _refused('archivé'));
      expect((await stored(t.id)).status, TransferStatus.sent);
      await expectLater(cancel(t, by: _cai), _refused('Seuls'));
      await cancel(t);
      expect(await balances(), [10000, 20000, 10000, 20000]);
    });
  });

  group('refus avant toute écriture', () {
    Future<void> untouched(Future<void> Function() action) async {
      final before = await balances();
      final count = (await legs('b1')).length + (await legs('b2')).length;
      await expectLater(action(), _refused());
      expect(await balances(), before);
      expect((await legs('b1')).length + (await legs('b2')).length, count);
      expect(box.pending, isEmpty);
      expect(box.refused, isEmpty);
      expect(pending.current, 0);
    }

    test('envoi : livres, droits et valeurs', () async {
      final past = DateTime.now().subtract(const Duration(days: 2));
      final over = DateTime.now().subtract(const Duration(days: 1));
      final late_ = _m('int', Role.caissierInterim, from: past, until: over);
      await untouched(() => send(to: _b1));
      await untouched(() => send(to: _book('b2', 'Studio', archived: true)));
      await untouched(() => send(from: _book('b1', 'Caisse', archived: true)));
      await untouched(() => send(by: _dst));
      await untouched(() => send(by: late_));
      await untouched(
        () => send(by: _m('rev', Role.caissier, status: MemberStatus.revoked)),
      );
      await untouched(() => send(amountCents: 0));
      await untouched(() => send(amountCents: -5));
      await untouched(() => send(amountCents: maxAmountCents + 1));
      await untouched(() => send(rateX100: 0));
      await untouched(() => send(note: 'x' * 501));
      await untouched(() => send(date: DateTime(1960)));
      await expectLater(send(by: late_), _refused('intérim'));
    });

    test('réception et annulation : droits, livre, statut', () async {
      final t = await stored(await send());
      final past = DateTime.now().subtract(const Duration(days: 2));
      final over = DateTime.now().subtract(const Duration(days: 1));
      final late_ = _m('int', Role.caissierInterim, from: past, until: over);
      await untouched(() => receive(t, by: _src));
      await untouched(() => receive(t, by: late_));
      await untouched(() => receive(t, to: _b1));
      await untouched(() => cancel(t, by: _src));
      await untouched(() => cancel(t, by: late_));
      await untouched(() => cancel(t, from: _b2));
      await untouched(
        () => cancel(t, by: _m('f2', Role.chargeFinances, books: const ['b2'])),
      );
      await untouched(
        () => cancel(t, from: _book('b1', 'Caisse', archived: true)),
      );
    });

    test('deux réceptions : la seconde lit « déjà reçu »', () async {
      final t = await stored(await send());
      await receive(t);
      // Le second écran montre encore le transfert en attente.
      await expectLater(receive(t, by: _cai), _refused('déjà été reçu'));
      await expectLater(cancel(t), _refused('déjà été reçu'));
      // Rien n'est parti : ces refus ne restent pas en file.
      expect(box.pending, isEmpty);
      expect(box.refused, isEmpty);
      expect(await balances(), [9000, 20000, 11000, 20000]);
      await expectLater(receive(await stored(t.id)), _refused('déjà été reçu'));
    });

    test('annulé puis reçu : refusé', () async {
      final t = await stored(await send());
      await cancel(t);
      await expectLater(receive(t), _refused('déjà été annulé'));
      expect(await balances(), [10000, 20000, 10000, 20000]);
    });
  });

  group('file durable', () {
    test('chaque jambe y porte son auteur, son livre et un libellé', () async {
      Future<OutboxEntry> during(Future<void> Function() step) async {
        final gate = db.gate = Completer<void>();
        final done = step();
        await _settle();
        final entry = box.pending.single;
        expect(pending.current, greaterThan(0));
        gate.complete();
        await done;
        db.gate = null;
        expect(box.pending, isEmpty);
        expect(pending.current, 0);
        return entry;
      }

      late String id;
      var e = await during(() async => id = await send());
      expect((e.byUid, e.bookId, e.bookName), ('cai', 'b1', 'Caisse'));
      expect(_plain(e.label), 'Transfert vers « Studio » de 10,00 \$');
      expect(e.opId, (await stored(id)).sendOpId);

      final t = await stored(id);
      e = await during(() => receive(t));
      expect((e.byUid, e.bookId, e.bookName), ('dst', 'b2', 'Studio'));
      expect(_plain(e.label), 'Transfert depuis « Caisse » de 10,00 \$');

      final other = await stored(await send());
      e = await during(() => cancel(other));
      expect((e.byUid, e.bookId, e.bookName), ('fin', 'b1', 'Caisse'));
      expect(
        _plain(e.label),
        'Annulation du transfert vers « Studio » de 10,00 \$',
      );
    });

    test('envoi refusé par le serveur : rangé dans les refus', () async {
      db.gate = Completer<void>()..future.ignore();
      final done = send();
      final check = expectLater(done, throwsA(isA<FirebaseException>()));
      await _settle();
      db.gate!.completeError(_denied);
      await check;
      expect(box.pending, isEmpty);
      final e = box.refused.single;
      expect(_plain(e.label), 'Transfert vers « Studio » de 10,00 \$');
      expect((e.byUid, e.bookName), ('cai', 'Caisse'));
      db.gate = null;
      expect(await balances(), [10000, 20000, 10000, 20000]);
    });

    test('réception refusée : message clair, transfert toujours là', () async {
      final t = await stored(await send());
      db.gate = Completer<void>()..future.ignore();
      final check = expectLater(receive(t), _refused('peut-être déjà'));
      await _settle();
      db.gate!.completeError(_denied);
      await check;
      expect(box.refused.single.bookName, 'Studio');
      db.gate = null;
      expect((await stored(t.id)).status, TransferStatus.sent);
    });

    test('réponse perdue : la jambe reste en file, à vérifier', () async {
      ops.check = (_, _) => throw _denied;
      db.gate = Completer<void>()..future.ignore();
      final check = expectLater(
        send(),
        throwsA(isA<OperationUnconfirmedException>()),
      );
      await _settle();
      db.gate!.completeError(
        FirebaseException(plugin: 'cloud_firestore', code: 'unavailable'),
      );
      await check;
      expect(box.pending, hasLength(1));
      expect(box.refused, isEmpty);
    });
  });

  group('sendAndReceive', () {
    late _QueuedFirestore queue;

    setUp(() async {
      queue = _QueuedFirestore();
      await build(queue);
    });

    ({Transfer transfer, Future<void> sent, Future<void> received}) both({
      Member? by,
      Book? to,
      int amountCents = 1000,
    }) => repo.sendAndReceive(
      _ws,
      by ?? _cai,
      from: _b1,
      to: to ?? _b2,
      currency: Currency.usd,
      amountCents: amountCents,
      rateX100: 280000,
      date: DateTime(2026, 12, 21),
    );

    test('hors ligne : les deux lots partent dans l\'ordre', () async {
      final done = both();
      await _settle();
      // Aucune réponse du serveur, et pourtant les deux sont remis.
      expect(queue.commits, hasLength(2));
      expect([for (final e in box.pending) e.bookId], ['b1', 'b2']);
      expect(await balances(), [10000, 20000, 10000, 20000]);
      expect(pending.current, greaterThan(0));

      queue.commits[0].complete();
      await done.sent;
      expect(await balances(), [9000, 20000, 10000, 20000]);
      expect((await stored(done.transfer.id)).status, TransferStatus.sent);
      queue.commits[1].complete();
      await done.received;
      expect(await balances(), [9000, 20000, 11000, 20000]);
      expect((await stored(done.transfer.id)).status, TransferStatus.received);
      expect(box.pending, isEmpty);
      expect(pending.current, 0);
    });

    test('réception refusée : l\'argent reste en transit', () async {
      final done = both();
      final check = expectLater(
        done.received,
        _refused('L\'argent a quitté le livre « Caisse » et reste en transit'),
      );
      await _settle();
      queue.commits[0].complete();
      await done.sent;
      queue.commits[1].completeError(_denied);
      await check;
      expect(await balances(), [9000, 20000, 10000, 20000]);
      expect(await inTransit(Currency.usd), 1000);
      expect(box.refused.single.bookId, 'b2');
    });

    test('envoi refusé : la réception l\'est aussi, un seul message', () async {
      final done = both();
      final check = expectLater(done.sent, throwsA(isA<FirebaseException>()));
      await _settle();
      queue.commits[0].completeError(_denied);
      queue.commits[1].completeError(_denied);
      await check;
      await done.received;
      expect(await balances(), [10000, 20000, 10000, 20000]);
      expect(box.refused, hasLength(2));
    });

    test('refus local : rien ne part, `received` se termine', () async {
      for (final done in [
        both(amountCents: 0),
        both(by: _src),
        both(to: _b1),
      ]) {
        await expectLater(done.sent, _refused());
        await done.received;
      }
      expect(queue.commits, isEmpty);
      expect(box.pending, isEmpty);
      expect(pending.current, 0);
    });
  });

  group('lecture', () {
    test('liste d\'un livre : en transit, départ et arrivée', () async {
      final a = await send();
      final b = await send(from: _b2, to: _b1, amountCents: 300);
      final c = await send(to: _book('b3', 'Autre'), amountCents: 50);
      final gone = await send(amountCents: 70);
      await cancel(await stored(gone));

      Future<Set<String>> ids(String book) async => {
        for (final t in (await repo.watchForBook(_ws, book).first).value) t.id,
      };
      expect(await ids('b1'), {a, b, c});
      expect(await ids('b2'), {a, b});
      expect(await ids('b3'), {c});

      // Une seule fois chacun, même avec les deux livres.
      final mine = await repo.watchInTransit(_ws, _cai).first;
      expect(inTransitCents(mine.value, Currency.usd), 1350);
      final other = await repo.watchInTransit(_ws, _dst).first;
      expect(inTransitCents(other.value, Currency.usd), 1300);
      final none = await repo
          .watchInTransit(_ws, _m('x', Role.caissier, books: const []))
          .first;
      expect(none.value, isEmpty);
    });

    test('la liste suit la réception', () async {
      final t = await stored(await send());
      final counts = <int>[];
      final sub = repo
          .watchForBook(_ws, 'b2')
          .listen((l) => counts.add(l.value.length));
      await _settle();
      await receive(t);
      await _settle();
      await sub.cancel();
      expect(counts.first, 1);
      expect(counts.last, 0);
    });

    test('documents illisibles : comptés une fois, le reste passe', () async {
      final id = await send();
      final good = await doc('transfers/$id');
      await db.doc('$_root/transfers/bad1').set({...good, 'currency': 'EUR'});
      await db.doc('$_root/transfers/bad2').set({
        'status': 'sent',
        'fromBookId': 'b1',
        'toBookId': 'b2',
      });
      for (final stream in [
        repo.watchForBook(_ws, 'b1'),
        repo.watchInTransit(_ws, _cai),
        repo.watchInTransit(_ws, _dir),
      ]) {
        final loaded = await stream.first;
        expect(loaded.value.map((t) => t.id), [id]);
        expect(loaded.skipped, 2);
      }
    });

    test('provenance : cache tant que le serveur n\'a pas répondu', () async {
      final scripted = ScriptedFirestore();
      final reader = TransferRepository(
        scripted,
        AuditLog(scripted),
        PendingWrites(),
        null,
      );
      final seen = <Loaded<List<Transfer>>>[];
      final sub = reader.watchInTransit(_ws, _dir).listen(seen.add);
      scripted.emitQuery('$_root/transfers', {}, cache: true);
      await _settle();
      scripted.emitQuery('$_root/transfers', {});
      await _settle();
      await sub.cancel();
      expect([for (final l in seen) l.fromCache], [true, false]);
    });
  });
}
