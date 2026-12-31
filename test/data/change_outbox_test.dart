import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:livre_de_caisse/data/audit_log.dart';
import 'package:livre_de_caisse/data/closure_repository.dart';
import 'package:livre_de_caisse/data/debt_repository.dart';
import 'package:livre_de_caisse/data/operation_repository.dart';
import 'package:livre_de_caisse/data/outbox.dart';
import 'package:livre_de_caisse/data/pending_writes.dart';
import 'package:livre_de_caisse/domain/book.dart';
import 'package:livre_de_caisse/domain/closure.dart';
import 'package:livre_de_caisse/domain/debt.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/operation.dart';
import 'package:livre_de_caisse/domain/role.dart';

import '../helpers/gated_firestore.dart';

const _ws = 'w1';
const _b = 'workspaces/$_ws/books/b1';
const _dir = Member(
  uid: 'dir',
  displayName: 'Ada',
  email: 'dir@radio.cd',
  role: Role.directeur,
);

final _book = Book(
  id: 'b1',
  name: 'Caisse',
  type: BookType.caisseEspeces,
  color: 1,
  archived: false,
  openingUsdCents: 10000,
  openingCdfCents: 0,
  balanceUsdCents: 10000,
  balanceCdfCents: 0,
  createdAt: DateTime.utc(2026, 1, 1),
);

Future<void> _settle() async {
  for (var i = 0; i < 40; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

/// Une correction prête à partir, et le document qu'elle touche.
typedef _Change = ({String path, Future<void> Function() send});

void main() {
  late SharedPreferences prefs;
  late GatedFirestore db;
  late Outbox box;
  late OperationRepository ops;
  late ClosureRepository closures;
  late DebtRepository debts;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    db = GatedFirestore();
    await db.doc(_b).set(_book.toCreateMap(lastAuditId: 'a0'));
    box = Outbox(prefs);
    final audit = AuditLog(db);
    final pending = PendingWrites();
    ops = OperationRepository(db, audit, pending: pending, outbox: box);
    closures = ClosureRepository(db, audit, pending, box);
    debts = DebtRepository(db, audit, pending, operations: ops, outbox: box);
  });

  Future<Operation> operation() async {
    final id = await ops.record(
      _ws,
      _dir,
      bookId: 'b1',
      bookName: 'Caisse',
      kind: OpKind.sortie,
      title: 'Loyer',
      currency: Currency.usd,
      amountCents: 500,
      rateX100: 284550,
      date: DateTime(2026, 12, 21),
      categoryId: 'autre',
      note: '',
    );
    final data = (await db.doc('$_b/operations/$id').get()).data()!;
    return Operation.fromMap('b1', id, Map<String, Object?>.from(data));
  }

  Future<Closure> closure() async {
    final id = await closures.submit(
      _ws,
      _dir,
      book: _book,
      countedUsdCents: 10000,
      countedCdfCents: 0,
      billsUsd: const {},
      billsCdf: const {},
      note: '',
    );
    final data = (await db.doc('$_b/closures/$id').get()).data()!;
    return Closure.fromMap('b1', id, data);
  }

  Future<Debt> debt() async {
    final d = Debt(
      id: 'd1',
      bookId: 'b1',
      side: DebtSide.payable,
      party: 'Fournisseur',
      clientId: null,
      phone: '',
      description: '',
      amountCents: 4000,
      currency: Currency.usd,
      dateMs: DateTime.utc(2026, 12, 1).millisecondsSinceEpoch,
      dueMs: null,
      status: DebtStatus.open,
      createdByUid: 'dir',
      createdByName: 'Ada',
      createdAt: 1700000000000,
      lastAuditId: null,
      rev: 1,
    );
    await db.doc('$_b/debts/d1').set(d.toMap());
    return d;
  }

  final changes = <String, Future<_Change> Function()>{
    'modification d\'une opération': () async {
      final op = await operation();
      return (
        path: '$_b/operations/${op.id}',
        send: () => ops.edit(
          _ws,
          _dir,
          before: op,
          after: Operation.fromMap('b1', op.id, {
            ...op.toMap(),
            'title': 'Loyer de juin',
          }),
        ),
      );
    },
    'suppression d\'une opération': () async {
      final op = await operation();
      return (
        path: '$_b/operations/${op.id}',
        send: () => ops.delete(_ws, _dir, op),
      );
    },
    'validation d\'une clôture': () async {
      final c = await closure();
      return (
        path: '$_b/closures/${c.id}',
        send: () => closures.validate(_ws, _dir, c, book: _book),
      );
    },
    'suppression d\'une clôture': () async {
      final c = await closure();
      return (
        path: '$_b/closures/${c.id}',
        send: () => closures.delete(_ws, _dir, c),
      );
    },
    'correction d\'une dette': () async {
      final d = await debt();
      return (
        path: '$_b/debts/d1',
        send: () => debts.edit(
          _ws,
          _dir,
          d,
          Debt.fromMap('b1', 'd1', {...d.toMap(), 'party': 'Autre'}),
        ),
      );
    },
    'classement d\'une dette': () async {
      final d = await debt();
      return (
        path: '$_b/debts/d1',
        send: () => debts.setStatus(_ws, _dir, d, DebtStatus.closed),
      );
    },
  };

  /// L'application redémarre et juge ce qui attendait.
  Future<Outbox> restart() async {
    await prefs.reload();
    return Outbox(prefs);
  }

  Future<void> judge(Outbox after) => after.reconcile(
    waitForPendingWrites: () async {},
    existsOnServer: (b, o) => fail('création cherchée'),
    changeOnServer: ops.changeOnServer,
    byUid: 'dir',
    stillSignedIn: () => true,
  );

  test(
    'deux corrections du même document, arrivées : rien à vérifier',
    () async {
      OutboxEntry entry(int rev) => OutboxEntry(
        opId: 'change~o1~$rev~dir',
        bookId: 'b1',
        bookName: '',
        label: 'Modification',
        dateLabel: '21/12/2026',
        firedAtMs: rev,
        byUid: 'dir',
        change: OutboxChange(
          path: '$_b/operations/o1',
          rev: rev,
          expect: const {},
        ),
      );
      final before = Outbox(prefs);
      await before.add(entry(2));
      await before.add(entry(3));
      await db.doc('$_b/operations/o1').set({'rev': 3});
      final after = await restart();
      await judge(after);
      expect([...after.pending, ...after.refused], isEmpty);
    },
  );

  for (final MapEntry(key: name, value: prepare) in changes.entries) {
    group(name, () {
      /// Envoyée, sans réponse du serveur.
      Future<(_Change, Future<void>)> sent() async {
        final change = await prepare();
        db.gate = Completer<void>();
        final done = change.send();
        unawaited(done.catchError((_) {}));
        await _settle();
        return (change, done);
      }

      test('confirmée : rien ne reste en file', () async {
        final change = await prepare();
        await change.send();
        expect([...box.pending, ...box.refused], isEmpty);
      });

      test('refusée : elle reste signalée', () async {
        final (_, done) = await sent();
        expect(box.pending.single.change, isNotNull);
        db.gate!.completeError(
          FirebaseException(
            plugin: 'cloud_firestore',
            code: 'permission-denied',
          ),
        );
        await expectLater(done, throwsA(anything));
        expect(box.pending, isEmpty);
        expect(box.refused.single.toVerify, isFalse);
      });

      test('perdue avant le serveur : signalée au redémarrage', () async {
        await sent();
        final after = await restart();
        await judge(after);
        expect(after.pending, isEmpty);
        expect(after.refused.single.toVerify, isFalse);
      });

      test('arrivée au serveur : rien à signaler au redémarrage', () async {
        final (_, done) = await sent();
        final after = await restart();
        db.gate!.complete();
        await done;
        await judge(after);
        expect([...after.pending, ...after.refused], isEmpty);
      });

      test('document changé depuis : à vérifier', () async {
        final (change, _) = await sent();
        await db.doc(change.path).update({'rev': 9});
        final after = await restart();
        await judge(after);
        expect(after.refused.single.toVerify, isTrue);
        expect(after.refused.single.notice, isNotEmpty);
      });
    });
  }
}
