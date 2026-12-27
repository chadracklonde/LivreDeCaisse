import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/data/audit_log.dart';
import 'package:livre_de_caisse/data/debt_repository.dart';
import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/data/operation_repository.dart';
import 'package:livre_de_caisse/data/outbox.dart';
import 'package:livre_de_caisse/data/pending_writes.dart';
import 'package:livre_de_caisse/domain/book.dart';
import 'package:livre_de_caisse/domain/debt.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/operation.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../domain/doc_fixtures.dart' show day;
import '../helpers/checked_operations.dart';
import '../helpers/gated_firestore.dart';
import '../helpers/recording_firestore.dart';
import '../helpers/scripted_firestore.dart';

const _ws = 'w1';
const _root = 'workspaces/$_ws';
const _b = '$_root/books/b1';

Member _m(
  String uid,
  Role role, {
  List<String> books = const ['b1'],
  DateTime? from,
  DateTime? until,
}) => Member(
  uid: uid,
  displayName: 'Nom',
  email: '$uid@radio.test',
  role: role,
  interimFrom: from,
  interimUntil: until,
  bookIds: books,
);

final _dir = _m('dir', Role.directeur, books: const []);
final _fin = _m('fin', Role.chargeFinances);
final _cai = _m('cai', Role.caissier);

Book _book({String id = 'b1', bool archived = false}) => Book(
  id: id,
  name: 'Caisse',
  type: BookType.caisseEspeces,
  color: 1,
  archived: archived,
  openingUsdCents: 10000,
  openingCdfCents: 20000,
  balanceUsdCents: 10000,
  balanceCdfCents: 20000,
  createdAt: DateTime.utc(2026, 1, 1),
);

/// Dette de 80,00 $ à encaisser.
Debt _debt({
  String id = 'd1',
  DebtSide side = DebtSide.receivable,
  String party = 'Jean Fictif',
  String phone = '',
  String description = 'Avance',
  Currency currency = Currency.usd,
  int amountCents = 8000,
  int? dateMs,
  int? dueMs,
  DebtStatus status = DebtStatus.open,
  int rev = 1,
}) => Debt(
  id: id,
  bookId: 'b1',
  side: side,
  party: party,
  clientId: null,
  phone: phone,
  description: description,
  currency: currency,
  amountCents: amountCents,
  dateMs: dateMs ?? day(2026, 12, 1),
  dueMs: dueMs,
  status: status,
  createdByUid: 'fin',
  createdByName: 'Nom',
  createdAt: 1700000000000,
  lastAuditId: null,
  rev: rev,
);

Operation _op(
  String id,
  int cents, {
  OpKind kind = OpKind.entree,
  Currency currency = Currency.usd,
  OpStatus status = OpStatus.active,
}) => Operation(
  id: id,
  bookId: 'b1',
  kind: kind,
  title: 'Remboursement — Jean Fictif',
  currency: currency,
  amountCents: cents,
  rateX100: 284550,
  date: DateTime.utc(2026, 12, 21),
  categoryId: 'autre',
  note: '',
  status: status,
  createdByUid: 'cai',
  createdByName: 'Nom',
  createdAt: DateTime.utc(2026, 12, 21, 8),
  createdAsInterim: false,
  updatedAt: null,
  lastAuditId: null,
  hasAttachment: false,
  rev: 1,
  transferId: null,
  toCurrency: null,
  toAmountCents: null,
);

Map<String, Object?> _link(String debtId) => {
  'debtId': debtId,
  'createdByUid': 'cai',
  'createdAt': 1700000000000,
};

DebtView _view(Debt d, {int paid = 0, bool complete = true}) => DebtView(
  d,
  debtStateOf(d, [
    if (paid > 0) _op('x', paid, kind: d.side.paymentKind),
  ], complete: complete),
);

String _plain(String s) => s.replaceAll(RegExp('[\u00a0\u202f]'), ' ');

Matcher _refused(String text) => throwsA(
  isA<OperationException>().having(
    (e) => _plain(e.messageFr),
    'messageFr',
    text,
  ),
);

Matcher _refusedWith(String part) => throwsA(
  isA<OperationException>().having(
    (e) => _plain(e.messageFr),
    'messageFr',
    contains(part),
  ),
);

/// Laisse arriver les instantanés, rattachements puis opérations.
Future<void> _settle() async {
  for (var i = 0; i < 10; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  late SharedPreferences prefs;
  late FakeFirebaseFirestore db;
  late Outbox box;
  late PendingWrites pending;
  late CheckedOperations ops;
  late DebtRepository repo;
  late DateTime now;

  Future<void> build(FakeFirebaseFirestore base) async {
    db = base;
    await db.doc(_b).set(_book().toCreateMap(lastAuditId: 'a0'));
    box = Outbox(prefs);
    pending = PendingWrites();
    final audit = AuditLog(db);
    ops = CheckedOperations(db, audit, pending: pending, outbox: box);
    repo = DebtRepository(db, audit, pending, operations: ops, now: () => now);
  }

  setUp(() async {
    now = DateTime.utc(2026, 12, 21, 12);
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    await build(FakeFirebaseFirestore());
  });

  Future<void> put(Debt d) => db.doc('$_b/debts/${d.id}').set(d.toMap());

  /// Remboursement déjà enregistré.
  Future<void> putPaid(String debtId, Operation o) async {
    await db.doc('$_b/operations/${o.id}').set(o.toMap());
    await db.doc('$_b/debtPayments/${o.id}').set(_link(debtId));
  }

  Future<Map<String, dynamic>> raw(String path) async =>
      (await db.doc(path).get()).data()!;

  Future<int> count(String path) async =>
      (await db.collection(path).get()).size;

  Future<String> pay(
    DebtView v, {
    Member? by,
    Book? book,
    int amountCents = 3000,
    String note = '',
    void Function()? onSent,
  }) => repo.pay(
    _ws,
    by ?? _cai,
    v,
    book: book ?? _book(),
    amountCents: amountCents,
    rateX100: 284550,
    date: DateTime(2026, 12, 21, 15, 30),
    categoryId: 'autre',
    note: note,
    onSent: onSent,
  );

  /// Aucun remboursement n'est parti, ni resté en file.
  Future<void> expectNothingPaid({int already = 0}) async {
    expect(await count('$_b/operations'), already);
    expect(await count('$_b/debtPayments'), already);
    expect((await raw(_b))['balanceUsdCents'], 10000);
    expect(box.pending, isEmpty);
    expect(box.refused, isEmpty);
    expect(pending.current, 0);
  }

  group('rembourser', () {
    test('trois documents : opération, rattachement, solde', () async {
      final recording = RecordingFirestore();
      await build(recording);
      await put(_debt());
      var sent = 0;
      final id = await pay(
        _view(_debt()),
        note: ' Acompte ',
        onSent: () => sent++,
      );
      expect(sent, 1);
      expect([
        for (final w in recording.batches.single) w['path'],
      ], unorderedEquals(['$_b/operations/$id', '$_b/debtPayments/$id', _b]));
      final o = Operation.fromMap('b1', id, await raw('$_b/operations/$id'));
      expect(o.title, 'Remboursement — Jean Fictif');
      expect(o.kind, OpKind.entree);
      expect((o.amountCents, o.currency), (3000, Currency.usd));
      expect(o.date, DateTime.utc(2026, 12, 21));
      expect(o.note, 'Acompte');
      expect(o.createdByUid, 'cai');
      expect((o.transferId, o.paymentId), (null, null));
      expect(await raw('$_b/debtPayments/$id'), {
        'debtId': 'd1',
        'createdByUid': 'cai',
        'createdAt': (await raw('$_b/operations/$id'))['createdAt'],
      });
      expect((await raw(_b))['balanceUsdCents'], 13000);
      expect((await raw(_b))['lastOpId'], id);
      expect(await raw('$_b/debts/d1'), _debt().toMap());
      expect(await count('$_root/audit'), 0);
      expect(box.pending, isEmpty);
    });

    test('dette à payer : une sortie, dans la devise de la dette', () async {
      final d = _debt(side: DebtSide.payable, currency: Currency.cdf);
      await put(d);
      final id = await pay(_view(d));
      final o = await raw('$_b/operations/$id');
      expect((o['kind'], o['currency']), ('out', 'CDF'));
      expect((await raw(_b))['balanceCdfCents'], 17000);
      expect((await raw(_b))['balanceUsdCents'], 10000);
    });

    test('titre coupé à 120 signes', () async {
      final d = _debt(party: 'J' * 120);
      await put(d);
      final id = await pay(_view(d));
      final title = (await raw('$_b/operations/$id'))['title'] as String;
      expect(title.length, 120);
      expect(title, startsWith('Remboursement — JJJ'));
    });

    test('en file avec son libellé, puis refusé par le serveur', () async {
      final gated = GatedFirestore();
      await build(gated);
      await put(_debt());
      gated.gate = Completer<void>();
      final result = pay(_view(_debt()), note: 'Acompte');
      final refused = expectLater(result, _refusedWith('Remboursement refusé'));
      await _settle();
      final e = box.pending.single;
      expect(_plain(e.label), 'Remboursement de 30,00 \$ — Jean Fictif');
      expect(e.details, 'Note : Acompte');
      expect(pending.current, 1);
      gated.gate!.completeError(
        FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied'),
      );
      await refused;
      expect(box.pending, isEmpty);
      expect(box.refused.single.opId, e.opId);
    });

    test('au-delà du reste : refusé, rien d\'écrit', () async {
      await put(_debt());
      await expectLater(
        pay(_view(_debt(), paid: 3000), amountCents: 5001),
        _refused('Il ne reste que 50,00 \$ à rembourser.'),
      );
      await expectLater(
        pay(_view(_debt(), paid: 8000), amountCents: 1),
        _refused('Cette dette est déjà entièrement remboursée.'),
      );
      await expectNothingPaid();
      await pay(_view(_debt(), paid: 3000), amountCents: 5000);
      expect(await count('$_b/debtPayments'), 1);
    });

    test(
      'écran en retard sur le cache : plafond relu, rien d\'écrit',
      () async {
        await put(_debt());
        await putPaid('d1', _op('o1', 3000));
        await putPaid('autre', _op('o2', 7000));
        await expectLater(
          pay(_view(_debt()), amountCents: 5001),
          _refused('Il ne reste que 50,00 \$ à rembourser.'),
        );
        await expectNothingPaid(already: 2);
      },
    );

    test('double appui : le second voit le premier et est refusé', () async {
      await put(_debt());
      final v = _view(_debt());
      final results = await Future.wait([
        for (var i = 0; i < 2; i++)
          pay(v, amountCents: 5000).then<Object>((id) => id, onError: (e) => e),
      ]);
      expect(results.first, isA<String>());
      expect(
        results.last,
        isA<OperationException>().having(
          (e) => _plain(e.messageFr),
          'messageFr',
          'Il ne reste que 30,00 \$ à rembourser.',
        ),
      );
      expect(await count('$_b/debtPayments'), 1);
      expect(box.pending, isEmpty);
    });

    test('hors ligne, un second remboursement n\'attend pas la réponse du '
        'premier', () async {
      final gated = GatedFirestore();
      await build(gated);
      await put(_debt());
      gated.gate = Completer<void>();
      var sent = 0;
      final all = [
        for (var i = 0; i < 2; i++)
          pay(_view(_debt()), amountCents: 1000, onSent: () => sent++),
      ];
      await _settle();
      expect(sent, 2);
      expect(box.pending, hasLength(2));
      gated.gate!.complete();
      await Future.wait(all);
      expect(await count('$_b/debtPayments'), 2);
    });

    test('un remboursement refusé ne bloque pas le suivant', () async {
      await put(_debt());
      final first = expectLater(
        pay(_view(_debt(), complete: true), amountCents: 5000),
        completes,
      );
      final second = expectLater(
        pay(_view(_debt()), amountCents: 5000),
        _refusedWith('Il ne reste que'),
      );
      final third = pay(_view(_debt()), amountCents: 3000);
      await (first, second, third).wait;
      expect(await count('$_b/debtPayments'), 2);
    });

    test('état incomplet : accepté, sans plafond', () async {
      await put(_debt());
      await putPaid('d1', _op('o1', 3000));
      await pay(_view(_debt(), complete: false), amountCents: 9000);
      expect(await count('$_b/debtPayments'), 2);
    });

    test('dette classée ou annulée, à l\'écran ou depuis', () async {
      for (final (status, word) in [
        (DebtStatus.closed, 'classée'),
        (DebtStatus.cancelled, 'annulée'),
      ]) {
        final text =
            'Cette dette est $word : elle ne reçoit plus de '
            'remboursement.';
        await put(_debt());
        await expectLater(pay(_view(_debt(status: status))), _refused(text));
        await put(_debt(status: status));
        await expectLater(pay(_view(_debt())), _refused(text));
      }
      await expectNothingPaid();
    });

    test('droits, livre et valeurs', () async {
      await put(_debt());
      final v = _view(_debt());
      final late = _m(
        'int',
        Role.caissierInterim,
        from: DateTime.utc(2026, 11, 1),
        until: DateTime.utc(2026, 12, 1),
      );
      await expectLater(pay(v, by: late), _refusedWith('période d\'intérim'));
      await expectLater(
        pay(v, by: _m('c2', Role.caissier, books: const ['b2'])),
        _refusedWith('pas accès au livre'),
      );
      await expectLater(
        pay(v, book: _book(archived: true)),
        _refusedWith('archivé'),
      );
      await expectLater(
        pay(
          v,
          by: _dir,
          book: _book(id: 'b2'),
        ),
        _refusedWith('où elle est tenue'),
      );
      await expectLater(
        pay(v, amountCents: 0),
        _refused('Le montant doit être supérieur à zéro.'),
      );
      await expectNothingPaid();
    });
  });

  group('suivre', () {
    late List<Loaded<List<DebtView>>> seen;
    StreamSubscription<Object?>? sub;

    void listen({bool closed = false}) {
      seen = [];
      sub = repo.watch(_ws, 'b1', closed: closed).listen(seen.add);
    }

    tearDown(() => sub?.cancel());

    DebtState state([String id = 'd1']) =>
        seen.last.value.singleWhere((v) => v.debt.id == id).state;

    test('supprimer l\'opération remonte le reste dû', () async {
      await put(_debt());
      listen();
      await _settle();
      expect((state().dueCents, state().complete), (8000, true));
      final id = await pay(seen.last.value.single);
      await _settle();
      expect((state().paidCents, state().dueCents), (3000, 5000));
      expect(state().complete, isTrue);
      await ops.delete(
        _ws,
        _fin,
        Operation.fromMap('b1', id, await raw('$_b/operations/$id')),
      );
      await _settle();
      expect((state().paidCents, state().dueCents), (0, 8000));
      expect(state().complete, isTrue);
    });

    test(
      'deux appareils hors ligne : remboursée en trop, jamais négatif',
      () async {
        await put(_debt());
        await putPaid('d1', _op('o1', 5000));
        await putPaid('d1', _op('o2', 5000));
        listen();
        await _settle();
        expect((state().dueCents, state().excessCents), (0, 2000));
      },
    );

    test(
      'opération pas encore reçue : incomplet, pour cette dette seule',
      () async {
        await put(_debt());
        await put(_debt(id: 'd2'));
        await db.doc('$_b/debtPayments/o1').set(_link('d1'));
        listen();
        await _settle();
        expect((state().complete, state().dueCents), (false, 8000));
        expect(state('d2').complete, isTrue);
        await db.doc('$_b/operations/o1').set(_op('o1', 3000).toMap());
        await _settle();
        expect((state().complete, state().dueCents), (true, 5000));
      },
    );

    test('ouvertes par échéance ; classées et annulées à part', () async {
      await put(_debt(id: 'sans'));
      await put(_debt(id: 'tard', dueMs: day(2026, 12, 30)));
      await put(_debt(id: 'tot', dueMs: day(2026, 12, 10)));
      await put(_debt(id: 'vieille', status: DebtStatus.cancelled));
      await put(
        _debt(
          id: 'recente',
          status: DebtStatus.closed,
          dateMs: day(2026, 12, 5),
        ),
      );
      await db.doc('$_b/debts/zz').set({'status': 'open'});
      listen();
      await _settle();
      expect(
        [for (final v in seen.last.value) v.debt.id],
        ['tot', 'tard', 'sans'],
      );
      expect(seen.last.skipped, 1);
      await sub!.cancel();
      listen(closed: true);
      await _settle();
      expect(
        [for (final v in seen.last.value) v.debt.id],
        ['recente', 'vieille'],
      );
    });

    test('watchOne suit la dette et ses remboursements', () async {
      final one = <Loaded<DebtView?>>[];
      final s = repo.watchOne(_ws, 'b1', 'd1').listen(one.add);
      await _settle();
      expect(one.last.value, isNull);
      expect((one.last.fromCache, one.last.incomplete), (false, false));
      await put(_debt());
      await putPaid('d1', _op('o1', 3000));
      await _settle();
      expect(one.last.value!.state.dueCents, 5000);
      expect(one.last.value!.state.complete, isTrue);
      await db.doc('$_b/debts/d1').set({'side': 'zz'});
      await _settle();
      expect((one.last.value, one.last.incomplete), (null, true));
      await s.cancel();
    });
  });

  group('requêtes et provenance', () {
    late ScriptedFirestore f;
    late List<Loaded<List<DebtView>>> seen;
    late List<Object> errors;
    late StreamSubscription<Object?> sub;
    const links = '$_b/debtPayments', operations = '$_b/operations';

    setUp(() {
      f = ScriptedFirestore()..keyedQueries = true;
      seen = [];
      errors = [];
      final audit = AuditLog(f);
      sub = DebtRepository(
        f,
        audit,
        PendingWrites(),
        operations: OperationRepository(f, audit),
      ).watch(_ws, 'b1').listen(seen.add, onError: errors.add);
    });
    tearDown(() => sub.cancel());

    DebtState state() => seen.last.value.first.state;

    void emitLinks(Iterable<String> ids, {bool cache = false}) => f.emitQuery(
      queryPath(links, ['d1']),
      {for (final id in ids) id: _link('d1')},
      cache: cache,
    );

    void emitOps(
      List<String> ids, {
      bool cache = false,
      bool pending = false,
    }) => f.emitQuery(
      queryPath(operations, ids),
      {for (final id in ids) id: _op(id, 100).toMap()},
      cache: cache,
      pending: pending,
    );

    test('65 remboursements : groupes de 30 au plus, puis plus aucune '
        'écoute', () async {
      final ids = [for (var i = 0; i < 65; i++) 'o$i'];
      f.emitQuery('$_b/debts', {'d1': _debt().toMap()});
      await _settle();
      emitLinks(ids);
      await _settle();
      expect([for (final w in f.whereIns) w.length], [1, 30, 30, 5]);
      emitOps(ids.sublist(0, 30));
      emitOps(ids.sublist(30, 60));
      await _settle();
      expect((state().paidCents, state().complete), (6000, false));
      emitOps(ids.sublist(60));
      await _settle();
      expect((state().paidCents, state().complete), (6500, true));

      // Un remboursement de plus ne relit que le dernier groupe.
      emitLinks([...ids, 'o65']);
      await _settle();
      expect(f.whereIns.last, [...ids.sublist(60), 'o65']);
      expect(f.whereIns.length, 5);
      expect((state().paidCents, state().complete), (6500, false));
      expect(f.listening, hasLength(5));

      await sub.cancel();
      expect(f.listening, isEmpty);
    });

    test('31 dettes : rattachements demandés par groupes de 30', () async {
      f.emitQuery('$_b/debts', {
        for (var i = 0; i < 31; i++) 'd$i': _debt(id: 'd$i').toMap(),
      });
      await _settle();
      expect([for (final w in f.whereIns) w.length], [30, 1]);
    });

    test('rien n\'est « aucun remboursement » avant le serveur', () async {
      f.emitQuery('$_b/debts', {'d1': _debt().toMap()}, cache: true);
      await _settle();
      expect((seen.last.fromCache, state().complete), (true, false));
      f.emitQuery('$_b/debts', {'d1': _debt().toMap()});
      emitLinks([], cache: true);
      await _settle();
      expect((seen.last.fromCache, state().complete), (false, false));
      emitLinks([]);
      await _settle();
      expect(state().complete, isTrue);
    });

    test('opération du cache ou en attente : comptée, à confirmer', () async {
      f.emitQuery('$_b/debts', {'d1': _debt().toMap()});
      await _settle();
      emitLinks(['o1']);
      await _settle();
      emitOps(['o1'], cache: true);
      await _settle();
      expect((state().paidCents, state().complete), (100, false));
      emitOps(['o1'], pending: true);
      await _settle();
      expect((state().paidCents, state().complete), (100, false));
      emitOps(['o1']);
      await _settle();
      expect(state().complete, isTrue);
    });

    test('lecture des opérations refusée : incomplet, liste gardée', () async {
      f.emitQuery('$_b/debts', {'d1': _debt().toMap()});
      await _settle();
      emitLinks(['o1']);
      await _settle();
      f.emitDocError(queryPath(operations, ['o1']), StateError('refusé'));
      await _settle();
      expect(seen.last.value, hasLength(1));
      expect(state().complete, isFalse);
    });

    test('lecture perdue après coup : à confirmer, puis relue', () async {
      f.emitQuery('$_b/debts', {'d1': _debt().toMap()});
      await _settle();
      emitLinks([]);
      await _settle();
      expect(state().complete, isTrue);
      f.emitDocError(queryPath(links, ['d1']), StateError('coupé'));
      await _settle();
      expect(state().complete, isFalse);
      f.emitQuery('$_b/debts', {'d1': _debt().toMap()});
      await _settle();
      expect(f.whereIns, [
        ['d1'],
        ['d1'],
      ]);
      emitLinks([]);
      await _settle();
      expect(state().complete, isTrue);
    });

    test('liste des dettes perdue : l\'erreur ressort, l\'ancienne liste ne '
        'revient pas', () async {
      f.emitQuery('$_b/debts', {'d1': _debt().toMap()});
      await _settle();
      emitLinks(['o1']);
      await _settle();
      emitOps(['o1']);
      await _settle();
      final before = seen.length;
      f.emitDocError('$_b/debts', StateError('refusé'));
      await _settle();
      expect(errors, hasLength(1));
      expect(f.listening, ['$_b/debts']);
      emitLinks(['o1']);
      emitOps(['o1']);
      await _settle();
      expect(seen, hasLength(before));
    });

    test('rattachement illisible : incomplet', () async {
      f.emitQuery('$_b/debts', {'d1': _debt().toMap()});
      await _settle();
      f.emitQuery(queryPath(links, ['d1']), {
        'o1': {'debtId': 'd1'},
      });
      await _settle();
      expect(state().complete, isFalse);
    });
  });

  group('dettes d\'un tiers', () {
    Future<void> putFor(String bookId, String? clientId, Debt d) => db
        .doc('$_root/books/$bookId/debts/${d.id}')
        .set({...d.toMap(), 'clientId': clientId});

    Future<void> putPaid(String bookId, String debtId, Operation o) async {
      await db.doc('$_root/books/$bookId/operations/${o.id}').set(o.toMap());
      await db
          .doc('$_root/books/$bookId/debtPayments/${o.id}')
          .set(_link(debtId));
    }

    test('dans les livres demandés seulement, avec leur reste', () async {
      await putFor('b1', 'c1', _debt());
      await putFor('b1', 'c2', _debt(id: 'autre'));
      await putFor('b1', null, _debt(id: 'nom seul'));
      await putFor('b2', 'c1', _debt(id: 'd2', dueMs: day(2026, 12, 24)));
      await putFor('b3', 'c1', _debt(id: 'secret'));
      await putPaid('b1', 'd1', _op('o1', 3000));
      await putPaid('b1', 'd1', _op('o2', 500, status: OpStatus.deleted));
      await putPaid('b2', 'd2', _op('o3', 1000));
      final l = await repo.readForClient(_ws, ['b1', 'b2'], 'c1');
      expect(
        [
          for (final v in l.value)
            (v.debt.bookId, v.debt.id, v.state.dueCents, v.state.complete),
        ],
        [('b2', 'd2', 7000, true), ('b1', 'd1', 5000, true)],
      );
      expect((l.fromCache, l.incomplete, l.skipped), (false, false, 0));
    });

    test('ouvertes d\'abord, puis classées et annulées', () async {
      await putFor('b1', 'c1', _debt(id: 'a', status: DebtStatus.cancelled));
      await putFor('b1', 'c1', _debt(id: 'b', status: DebtStatus.closed));
      await putFor('b1', 'c1', _debt(id: 'c'));
      final l = await repo.readForClient(_ws, ['b1'], 'c1');
      expect(l.value.first.debt.id, 'c');
      expect(l.value, hasLength(3));
    });

    test('aucun livre : rien n\'est lu', () async {
      final f = ScriptedFirestore();
      final audit = AuditLog(f);
      final l = await DebtRepository(
        f,
        audit,
        PendingWrites(),
        operations: OperationRepository(f, audit),
      ).readForClient(_ws, const [], 'c1');
      expect(l.value, isEmpty);
      expect(f.gets, isEmpty);
    });

    test('échéances proches : bornes comprises, ouvertes seulement', () async {
      final from = DateTime.utc(2026, 12, 22).millisecondsSinceEpoch;
      final to = DateTime.utc(2026, 12, 24).millisecondsSinceEpoch;
      const day = Duration.millisecondsPerDay;
      Future<void> put(
        String bookId,
        String id,
        int? dueMs, [
        DebtStatus status = DebtStatus.open,
      ]) => db.doc('workspaces/$_ws/books/$bookId/debts/$id').set({
        ..._debt(id: id, status: status).toMap(),
        'dueMs': dueMs,
      });
      await put('b1', 'avant', from - day);
      await put('b1', 'fin', to);
      await put('b2', 'debut', from);
      await put('b1', 'apres', to + day);
      await put('b1', 'sans', null);
      await put('b1', 'classee', from, DebtStatus.closed);
      await putPaid('b1', 'fin', _op('o1', 3000));
      final l = await repo.readDue(_ws, ['b1', 'b2'], fromMs: from, toMs: to);
      expect(
        [for (final v in l.value) (v.debt.bookId, v.debt.id, v.state.dueCents)],
        [('b2', 'debut', 8000), ('b1', 'fin', 5000)],
      );
      expect((l.fromCache, l.skipped), (false, 0));
    });

    group('requêtes et provenance', () {
      late ScriptedFirestore f;
      late DebtRepository scripted;
      late Map<String, Map<String, dynamic>> debts, links, operations;
      Object? linksError;
      var serverDown = false;

      setUp(() {
        serverDown = false;
        linksError = null;
        debts = {'d1': _debt().toMap()};
        links = {'o1': _link('d1')};
        operations = {'o1': _op('o1', 3000).toMap()};
        f = ScriptedFirestore()
          ..keyedQueries = true
          ..onGet = (path, source) {
            if (serverDown && source == Source.server) {
              throw FirebaseException(plugin: 'f', code: 'unavailable');
            }
            if (path.contains('/debtPayments')) {
              if (linksError case final e?) throw e;
              return links;
            }
            return path.contains('/operations') ? operations : debts;
          };
        final audit = AuditLog(f);
        scripted = DebtRepository(
          f,
          audit,
          PendingWrites(),
          operations: OperationRepository(f, audit),
        );
      });

      Future<Loaded<List<DebtView>>> read() =>
          scripted.readForClient(_ws, ['b1'], 'c1');

      test('échéances proches : les remboursements d’une dette classée ne se '
          'lisent pas', () async {
        debts = {
          'd1': _debt(status: DebtStatus.closed).toMap(),
          'x': {'side': 'futur'},
        };
        final l = await scripted.readDue(_ws, ['b1'], fromMs: 0, toMs: 1);
        expect((l.value.length, l.skipped), (0, 1));
        expect(f.gets, hasLength(1));
      });

      test('31 dettes : rattachements par groupes de 30', () async {
        debts = {for (var i = 0; i < 31; i++) 'd$i': _debt(id: 'd$i').toMap()};
        links = operations = {};
        expect((await read()).value, hasLength(31));
        expect(f.filters, [('clientId', 'c1')]);
        expect(f.whereIns.map((l) => l.length), [30, 1]);
      });

      test('hors ligne : un seul essai du serveur, tout à confirmer', () async {
        serverDown = true;
        final l = await read();
        expect(l.fromCache, isTrue);
        expect(l.value.single.state.dueCents, 5000);
        expect(l.value.single.state.complete, isFalse);
        expect(f.gets.where((g) => g.$2 == Source.server), hasLength(1));
      });

      test('opération pas arrivée, ou rattachement illisible : à '
          'confirmer', () async {
        operations = {};
        expect((await read()).value.single.state.complete, isFalse);
        operations = {'o1': _op('o1', 3000).toMap()};
        links = {
          'o1': _link('d1'),
          'x': {'debtId': 'd1'},
        };
        expect((await read()).value.single.state.complete, isFalse);
      });

      test('dette illisible comptée', () async {
        debts['x'] = {'side': 'futur'};
        final l = await read();
        expect((l.value.length, l.skipped), (1, 1));
      });

      test('un refus ressort', () async {
        linksError = FirebaseException(plugin: 'f', code: 'permission-denied');
        await expectLater(read(), throwsA(isA<FirebaseException>()));
      });
    });
  });

  group('créer', () {
    test(
      'auteur, heure et statut posés ici ; la caisse ne bouge pas',
      () async {
        final id = await repo.create(
          _ws,
          _fin,
          _debt(party: ' Jean Fictif ', status: DebtStatus.closed, rev: 7),
        );
        expect(id, isNot('d1'));
        expect(await raw('$_b/debts/$id'), {
          ..._debt().toMap(),
          'createdAt': now.millisecondsSinceEpoch,
        });
        expect((await raw(_b))['balanceUsdCents'], 10000);
        expect(await count('$_root/audit'), 0);
      },
    );

    test('par un caissier : refusé', () async {
      await expectLater(
        repo.create(_ws, _cai, _debt()),
        _refused(
          'Les dettes sont tenues par le Directeur et le Chargé des finances.',
        ),
      );
      await expectLater(
        repo.create(
          _ws,
          _m('f2', Role.chargeFinances, books: const ['b2']),
          _debt(),
        ),
        _refused('Vous n\'avez pas accès à ce livre.'),
      );
      expect(await count('$_b/debts'), 0);
    });

    test('valeurs hors bornes', () async {
      for (final (draft, part) in [
        (_debt(party: '  '), 'obligatoire'),
        (_debt(party: 'a' * 121), '120'),
        (_debt(phone: '1' * 33), '32'),
        (_debt(description: 'a' * 301), '300'),
        (_debt(amountCents: 0), 'supérieur à zéro'),
        (_debt(amountCents: maxAmountCents + 1), 'maximum'),
        (_debt(dateMs: day(2026, 12, 1) + 1), 'date'),
        (_debt(dueMs: day(2026, 11, 30)), 'échéance'),
      ]) {
        await expectLater(repo.create(_ws, _dir, draft), _refusedWith(part));
      }
      expect(await count('$_b/debts'), 0);
      await repo.create(_ws, _dir, _debt(dueMs: day(2026, 12, 1)));
    });

    test('hors ligne : remise aussitôt, en attente jusqu\'au réseau', () async {
      final gated = GatedFirestore();
      await build(gated);
      gated.gate = Completer<void>();
      var sent = false;
      final result = repo.create(_ws, _fin, _debt(), onSent: () => sent = true);
      await _settle();
      expect((sent, pending.current), (true, 1));
      gated.gate!.complete();
      await result;
      expect(pending.current, 0);
    });
  });

  group('corriger', () {
    test('seuls les champs changés, une révision et le journal', () async {
      final recording = RecordingFirestore();
      await build(recording);
      final before = _debt(rev: 3);
      await put(before);
      await repo.edit(
        _ws,
        _fin,
        before,
        _debt(rev: 3, amountCents: 5000, dueMs: day(2026, 12, 30)),
      );
      final [update, entry] = recording.batches.single;
      final auditId = (entry['path']! as String).split('/').last;
      expect(update['path'], '$_b/debts/d1');
      expect(update['data'], {
        'amountCents': 5000,
        'dueMs': day(2026, 12, 30),
        'lastAuditId': auditId,
        'rev': 4,
      });
      final a = await raw('$_root/audit/$auditId');
      expect(
        (a['action'], a['bookId'], a['targetId']),
        ('debtEdited', 'b1', 'd1'),
      );
      expect(
        _plain(a['detail'] as String),
        'Dette modifiée : « Jean Fictif » (montant : 80,00 \$ → 50,00 \$, '
        'échéance : aucune → 30/12/2026)',
      );
    });

    test('sans changement : rien n\'est écrit', () async {
      final recording = RecordingFirestore();
      await build(recording);
      await repo.edit(_ws, _fin, _debt(), _debt(party: 'Jean Fictif '));
      expect(recording.batches, isEmpty);
    });

    test('refus', () async {
      await put(_debt());
      Future<void> edit(Debt after, {Debt? before, Member? by}) =>
          repo.edit(_ws, by ?? _fin, before ?? _debt(), after);
      await expectLater(
        edit(_debt(party: 'X'), by: _cai),
        _refusedWith('tenues par le Directeur'),
      );
      await expectLater(
        edit(_debt(side: DebtSide.payable)),
        _refusedWith('ne changent pas'),
      );
      await expectLater(
        edit(_debt(currency: Currency.cdf)),
        _refusedWith('ne changent pas'),
      );
      await expectLater(
        edit(_debt(status: DebtStatus.closed)),
        _refusedWith('statut'),
      );
      final gone = _debt(status: DebtStatus.cancelled);
      await expectLater(edit(gone, before: gone), _refusedWith('annulée'));
      expect(await raw('$_b/debts/d1'), _debt().toMap());
    });
  });

  group('changer de statut', () {
    test('classer puis rouvrir : statut et révision, sans journal', () async {
      await put(_debt());
      await repo.setStatus(_ws, _fin, _debt(), DebtStatus.closed);
      expect(
        await raw('$_b/debts/d1'),
        _debt(status: DebtStatus.closed, rev: 2).toMap(),
      );
      await repo.setStatus(
        _ws,
        _dir,
        _debt(status: DebtStatus.closed, rev: 2),
        DebtStatus.open,
      );
      expect(await raw('$_b/debts/d1'), _debt(rev: 3).toMap());
      expect(await count('$_root/audit'), 0);
    });

    test('annuler : tracé', () async {
      await put(_debt());
      await putPaid('d1', _op('o1', 3000, status: OpStatus.deleted));
      await putPaid('autre', _op('o2', 3000));
      await repo.setStatus(_ws, _fin, _debt(), DebtStatus.cancelled);
      final d = await raw('$_b/debts/d1');
      expect((d['status'], d['rev']), ('cancelled', 2));
      final a = await raw('$_root/audit/${d['lastAuditId']}');
      expect(
        (a['action'], a['bookId'], a['targetId']),
        ('debtCancelled', 'b1', 'd1'),
      );
      expect(
        _plain(a['detail'] as String),
        'Dette annulée : 80,00 \$, à encaisser — Jean Fictif',
      );
    });

    test('annuler avec un remboursement actif : refusé', () async {
      await put(_debt());
      for (final o in [
        _op('o1', 3000),
        // Corrigée depuis : elle reste rattachée.
        _op('o1', 3000, currency: Currency.cdf),
        _op('o1', 3000, kind: OpKind.sortie),
      ]) {
        await putPaid('d1', o);
        await expectLater(
          repo.setStatus(_ws, _fin, _debt(), DebtStatus.cancelled),
          _refused(
            'Cette dette a déjà des remboursements : supprimez-les d\'abord '
            'dans le livre.',
          ),
        );
      }
      expect(await raw('$_b/debts/d1'), _debt().toMap());
    });

    test(
      'annuler avec un remboursement illisible ou absent : refusé',
      () async {
        await put(_debt());
        Future<void> refused() => expectLater(
          repo.setStatus(_ws, _fin, _debt(), DebtStatus.cancelled),
          _refusedWith('n\'ont pas pu être vérifiés'),
        );
        await db.doc('$_b/debtPayments/o1').set(_link('d1'));
        await refused();
        await db.doc('$_b/operations/o1').set({'kind': 'zz'});
        await refused();
        await db.doc('$_b/debtPayments/o1').set({'debtId': 'd1'});
        await refused();
        expect(await raw('$_b/debts/d1'), _debt().toMap());
      },
    );

    test('annuler sans réponse du serveur : refusé, rien ne part', () async {
      final f = ScriptedFirestore()
        ..onGet = (_, source) => source == Source.server
            ? throw FirebaseException(
                plugin: 'cloud_firestore',
                code: 'unavailable',
              )
            : <String, JsonMap>{};
      final audit = AuditLog(f);
      final offline = DebtRepository(
        f,
        audit,
        PendingWrites(),
        operations: OperationRepository(f, audit),
      );
      await expectLater(
        offline.setStatus(_ws, _fin, _debt(), DebtStatus.cancelled),
        _refusedWith('n\'ont pas pu être vérifiés'),
      );
      expect(f.commits, isEmpty);
    });

    test('refus : caissier, déjà annulée, statut inchangé', () async {
      await expectLater(
        repo.setStatus(_ws, _cai, _debt(), DebtStatus.closed),
        _refusedWith('tenues par le Directeur'),
      );
      await expectLater(
        repo.setStatus(
          _ws,
          _fin,
          _debt(status: DebtStatus.cancelled),
          DebtStatus.open,
        ),
        _refused('Cette dette est annulée : elle ne change plus.'),
      );
      await expectLater(
        repo.setStatus(_ws, _fin, _debt(), DebtStatus.open),
        _refused('Cette dette est déjà ouverte.'),
      );
    });

    test('refusé par le serveur : dit pourquoi', () async {
      final gated = GatedFirestore();
      await build(gated);
      await put(_debt());
      gated.gate = Completer<void>()
        ..future.ignore()
        ..completeError(
          FirebaseException(
            plugin: 'cloud_firestore',
            code: 'permission-denied',
          ),
        );
      await expectLater(
        repo.setStatus(_ws, _fin, _debt(), DebtStatus.closed),
        _refusedWith('modifiée entre-temps'),
      );
    });
  });

  // Les lots exacts, rejoués sur les vraies règles par debts.test.js.
  test('lots conformes à test/rules/debt_batches.json', () async {
    final recording = RecordingFirestore();
    await build(recording);
    Future<Debt> stored(String id) async =>
        Debt.fromMap('b1', id, await raw('$_b/debts/$id'));

    final first = await repo.create(_ws, _fin, _debt());
    await repo.edit(
      _ws,
      _fin,
      await stored(first),
      _debt(id: first, amountCents: 9000, dueMs: day(2026, 12, 30)),
    );
    await pay(_view(await stored(first)));
    await repo.setStatus(_ws, _fin, await stored(first), DebtStatus.closed);
    await repo.setStatus(_ws, _dir, await stored(first), DebtStatus.open);
    final second = await repo.create(
      _ws,
      _dir,
      _debt(side: DebtSide.payable, currency: Currency.cdf),
    );
    await repo.setStatus(_ws, _fin, await stored(second), DebtStatus.cancelled);
    final third = await repo.create(_ws, _fin, _debt(side: DebtSide.payable));
    await pay(_view(await stored(third)), note: 'Acompte');

    // Identifiants tirés au hasard : renommés dans l'ordre d'apparition.
    var text = recording.batchesJson().replaceAll('$_root/', 'workspaces/wsA/');
    final names = <String, String>{};
    final seen = <String, int>{};
    for (final m in RegExp(
      '"workspaces/wsA/(?:books/b1/)?(debt|operation|audit)s?/([^"]+)"',
    ).allMatches(text)) {
      final kind = m.group(1)!;
      names.putIfAbsent(m.group(2)!, () {
        seen[kind] = (seen[kind] ?? 0) + 1;
        return '$kind${seen[kind]}';
      });
    }
    names.forEach((from, to) => text = text.replaceAll(from, to));
    expect(
      jsonDecode(text),
      jsonDecode(File('test/rules/debt_batches.json').readAsStringSync()),
      reason: text,
    );
  });
}
