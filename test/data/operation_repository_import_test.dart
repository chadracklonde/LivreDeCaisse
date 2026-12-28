import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:livre_de_caisse/data/audit_log.dart';
import 'package:livre_de_caisse/data/book_repository.dart';
import 'package:livre_de_caisse/data/operation_repository.dart';
import 'package:livre_de_caisse/data/outbox.dart';
import 'package:livre_de_caisse/data/pending_writes.dart';
import 'package:livre_de_caisse/domain/book.dart';
import 'package:livre_de_caisse/domain/cashbook_import.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/operation.dart';
import 'package:livre_de_caisse/domain/role.dart';

import '../domain/cashbook_fixtures.dart';
import '../helpers/checked_operations.dart';
import '../helpers/import_firestore.dart';
import '../helpers/restore_fixtures.dart';
import '../helpers/scripted_firestore.dart';

const _ws = 'w1';
const _book = 'workspaces/$_ws/books/b1';

Member _m(Role role, {MemberStatus status = MemberStatus.active}) => Member(
  uid: 'dir',
  displayName: 'Nom dir',
  email: 'dir@radio.cd',
  role: role,
  status: status,
  bookIds: const ['b1'],
);

final _dir = _m(Role.directeur);

Operation _op(CashbookLine line, {int rateX100 = 284550}) => cashbookOperation(
  line,
  bookId: 'b1',
  by: _dir,
  rateX100: rateX100,
  createdAt: DateTime.utc(2026, 12, 25),
);

FirebaseException _error(String code) =>
    FirebaseException(plugin: 'cloud_firestore', code: code);

void main() {
  late ImportFirestore db;
  late PendingWrites pending;
  late Outbox outbox;
  late CheckedOperations ops;
  final lines = parseCashbook(smallFile()).lines;

  Future<Map<String, dynamic>> book() async =>
      (await db.doc(_book).get()).data()!;
  Future<int> count() async =>
      (await db.collection('$_book/operations').get()).size;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = ImportFirestore();
    await db
        .doc(_book)
        .set(
          Book(
            id: 'b1',
            name: 'Caisse',
            type: BookType.caisseEspeces,
            color: 1,
            archived: false,
            openingUsdCents: 0,
            openingCdfCents: 0,
            balanceUsdCents: 0,
            balanceCdfCents: 0,
            createdAt: DateTime.utc(2026),
          ).toCreateMap(lastAuditId: 'x'),
        );
    pending = PendingWrites();
    outbox = Outbox(await SharedPreferences.getInstance());
    ops = CheckedOperations(db, AuditLog(db), pending: pending, outbox: outbox);
  });

  group('importLine', () {
    test('l\'opération et le livre dans une seule transaction', () async {
      final op = _op(lines[1]);
      expect(await ops.importLine(_ws, _dir, op), isTrue);
      expect(db.transactions, 1);
      final saved = await db.doc('$_book/operations/${op.id}').get();
      expect(saved.data(), op.toMap());
      final b = await book();
      expect(b['balanceCdfCents'], -150000);
      expect(b['balanceUsdCents'], 0);
      expect(b['lastOpId'], op.id);
    });

    test('tout le petit fichier : solde du fichier', () async {
      for (final l in lines) {
        expect(await ops.importLine(_ws, _dir, _op(l)), isTrue);
      }
      expect((await book())['balanceCdfCents'], 600000);
      expect(await count(), 8);
      expect(db.transactions, 8);
    });

    test('un change : les deux soldes bougent', () async {
      final op = Operation.fromMap(
        'b1',
        'rs_1',
        savedOp(kind: 'exchange', cents: 1000),
      );
      expect(await ops.importLine(_ws, _dir, op), isTrue);
      final b = await book();
      expect(b['balanceUsdCents'], -1000);
      expect(b['balanceCdfCents'], 2800000);
    });

    test(
      'réponse perdue, ligne enregistrée : faux, comptée une fois',
      () async {
        for (final code in ['unavailable', 'permission-denied']) {
          db.afterCommit = () => throw _error(code);
          final op = _op(lines[code == 'unavailable' ? 0 : 1]);
          expect(await ops.importLine(_ws, _dir, op), isFalse);
        }
        expect((await book())['balanceCdfCents'], 1000000 - 150000);
        expect(await count(), 2);
      },
    );

    test('refusée et absente : l\'erreur remonte', () async {
      db.beforeCommit = () => throw _error('permission-denied');
      await expectLater(
        ops.importLine(_ws, _dir, _op(lines[0])),
        throwsA(
          isA<FirebaseException>().having(
            (e) => e.code,
            'code',
            'permission-denied',
          ),
        ),
      );
      expect(await count(), 0);
    });

    test('relecture impossible : issue inconnue, cause gardée', () async {
      final cause = _error('resource-exhausted');
      db.beforeCommit = () => throw cause;
      ops.check = (_, _) async => throw _error('unavailable');
      await expectLater(
        ops.importLine(_ws, _dir, _op(lines[0])),
        throwsA(
          isA<OperationUnconfirmedException>().having(
            (e) => e.cause,
            'cause',
            same(cause),
          ),
        ),
      );
    });

    testWidgets('relecture sans réponse : issue inconnue après 15 s', (
      tester,
    ) async {
      db.beforeCommit = () => throw _error('unavailable');
      ops.check = (_, _) => Completer<bool>().future;
      Object? error;
      unawaited(
        ops
            .importLine(_ws, _dir, _op(lines[0]))
            .then<void>((_) {}, onError: (Object e) => error = e),
      );
      await tester.pump(const Duration(seconds: 14));
      expect(error, isNull);
      await tester.pump(const Duration(seconds: 2));
      expect(error, isA<OperationUnconfirmedException>());
    });

    test('hors de la file durable, comptée en attente', () async {
      final gate = Completer<void>();
      db.beforeCommit = () => gate.future;
      final write = ops.importLine(_ws, _dir, _op(lines[0]));
      await pumpEventQueue();
      expect(pending.current, 1);
      expect([...outbox.pending, ...outbox.refused], isEmpty);
      gate.complete();
      await write;
      expect(pending.current, 0);
      expect([...outbox.pending, ...outbox.refused], isEmpty);
    });

    test('refusé avant tout envoi', () async {
      final op = _op(lines[0]);
      for (final by in [
        _m(Role.chargeFinances),
        _m(Role.caissier),
        _m(Role.directeur, status: MemberStatus.revoked),
      ]) {
        await expectLater(
          ops.importLine(_ws, by, op),
          throwsA(isA<OperationException>()),
        );
      }
      await expectLater(
        ops.importLine(_ws, _dir, _op(lines[0], rateX100: 0)),
        throwsA(isA<OperationException>()),
      );
      expect(db.transactions, 0);
      expect(pending.current, 0);
    });
  });

  group('importedIds', () {
    test('seulement les identifiants `cb_`, supprimées comprises', () async {
      final a = _op(lines[0]), b = _op(lines[1]);
      await ops.importLine(_ws, _dir, a);
      await ops.importLine(_ws, _dir, b);
      await db.doc('$_book/operations/${b.id}').update({
        'status': OpStatus.deleted.name,
      });
      for (final id in ['cbAuto', 'caAuto', 'dAuto', 'Zauto']) {
        await db.doc('$_book/operations/$id').set(a.toMap());
      }
      await db.doc('workspaces/$_ws/books/b2/operations/cb_x').set(a.toMap());
      expect(await ops.importedIds(_ws, 'b1'), {a.id, b.id});
    });

    test('un autre préfixe : seulement les siens', () async {
      final a = _op(lines[0]);
      for (final id in ['rs_1', 'rsAuto', 'cb_1', 'rt_1']) {
        await db.doc('$_book/operations/$id').set(a.toMap());
      }
      expect(await ops.importedIds(_ws, 'b1', prefix: 'rs_'), {'rs_1'});
      expect(await ops.importedIds(_ws, 'b1'), {'cb_1'});
    });

    test('lus sur le serveur, jamais dans le cache', () async {
      final scripted = ScriptedFirestore()
        ..queryDocs = {'cb_1': const {}}
        ..cacheDocs = const {};
      final repo = OperationRepository(scripted, AuditLog(scripted));
      expect(await repo.importedIds(_ws, 'b1'), {'cb_1'});
      expect(scripted.gets, [('$_book/operations', Source.server)]);
    });
  });

  group('logImport', () {
    test('une entrée au journal, dans une transaction', () async {
      await ops.logImport(_ws, _dir, bookId: 'b1', detail: 'Import');
      expect(db.transactions, 1);
      final entries = await db.collection('workspaces/$_ws/audit').get();
      final e = entries.docs.single.data();
      expect(e['action'], 'operationsImported');
      expect(e['bookId'], 'b1');
      expect(e['targetId'], 'b1');
      expect(e['uid'], 'dir');
      expect(e['detail'], 'Import');
    });

    test('Directeur seul', () async {
      await expectLater(
        ops.logImport(
          _ws,
          _m(Role.chargeFinances),
          bookId: 'b1',
          detail: 'Import',
        ),
        throwsA(isA<OperationException>()),
      );
      expect(db.transactions, 0);
    });
  });

  group('livre lu sur le serveur', () {
    test('solde du moment ; `null` s\'il n\'existe pas', () async {
      final books = BookRepository(db, AuditLog(db));
      await ops.importLine(_ws, _dir, _op(lines[0]));
      expect((await books.fromServer(_ws, 'b1'))!.balanceCdfCents, 1000000);
      expect(await books.fromServer(_ws, 'absent'), isNull);
    });

    test('jamais d\'après le cache, ni avec une écriture en attente', () async {
      final scripted = ScriptedFirestore();
      final books = BookRepository(scripted, AuditLog(scripted));
      expect(await books.fromServer(_ws, 'b1'), isNull);
      expect(scripted.gets, [(_book, Source.server)]);
      scripted
        ..getData = (await db.doc(_book).get()).data()
        ..getPending = true;
      await expectLater(books.fromServer(_ws, 'b1'), throwsStateError);
    });
  });
}
