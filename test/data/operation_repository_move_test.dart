import 'dart:async';
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:livre_de_caisse/data/cash_services.dart';
import 'package:livre_de_caisse/data/operation_repository.dart';
import 'package:livre_de_caisse/data/outbox.dart';
import 'package:livre_de_caisse/domain/book.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/operation.dart';
import 'package:livre_de_caisse/domain/role.dart';

import '../helpers/checked_operations.dart';
import '../helpers/gated_firestore.dart';

const _ws = 'w1';
const _src = 'workspaces/$_ws/books/b1';
const _dst = 'workspaces/$_ws/books/b2';
const _original = '$_src/operations/op1';
const _notDeleted = "copiée, mais l'originale n'a pas pu être supprimée";

Member _m(
  String uid,
  Role role, {
  DateTime? from,
  DateTime? until,
  List<String> books = const ['b1', 'b2'],
}) => Member(
  uid: uid,
  displayName: 'Nom $uid',
  email: '$uid@radio.cd',
  role: role,
  interimFrom: from,
  interimUntil: until,
  bookIds: books,
);

Book _book(String id, String name, {bool archived = false}) => Book(
  id: id,
  name: name,
  type: BookType.caisseEspeces,
  color: 1,
  archived: archived,
  openingUsdCents: 0,
  openingCdfCents: 0,
  balanceUsdCents: 0,
  balanceCdfCents: 0,
  createdAt: DateTime.utc(2026, 1, 1),
);

Operation _op({
  OpKind kind = OpKind.sortie,
  OpStatus status = OpStatus.active,
  bool photo = false,
  String? transferId,
  int rev = 3,
}) => Operation(
  id: 'op1',
  bookId: 'b1',
  kind: kind,
  title: 'Loyer',
  currency: Currency.usd,
  amountCents: 1500,
  rateX100: 284550,
  date: DateTime.utc(2026, 12, 5),
  categoryId: 'loyerLocaux',
  note: 'Ancienne note',
  status: status,
  createdByUid: 'cai',
  createdByName: 'Nom cai',
  createdAt: DateTime.utc(2026, 12, 5, 9),
  createdAsInterim: true,
  updatedAt: null,
  lastAuditId: 'a1',
  hasAttachment: photo,
  rev: rev,
  transferId: transferId,
  toCurrency: kind == OpKind.change ? Currency.cdf : null,
  toAmountCents: kind == OpKind.change ? 4200000 : null,
);

/// Compte les lots remis et peut faire échouer le n-ième (à partir de 1).
class _Db extends GatedFirestore {
  int commits = 0;
  final failures = <int, Object>{};

  /// Appelé avant chaque lot, avec son rang.
  Future<void> Function(int n)? before;

  @override
  WriteBatch batch() => _Batch(this, super.batch());
}

class _Batch implements WriteBatch {
  _Batch(this._db, this._inner);

  final _Db _db;
  final WriteBatch _inner;

  @override
  Future<void> commit() async {
    final n = ++_db.commits;
    await _db.before?.call(n);
    final failure = _db.failures[n];
    if (failure != null) throw failure;
    await _inner.commit();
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

FirebaseException _error(String code) =>
    FirebaseException(plugin: 'cloud_firestore', code: code);

Matcher _says(String text) => throwsA(
  isA<OperationException>().having(
    (e) => e.messageFr,
    'messageFr',
    contains(text),
  ),
);

void main() {
  late _Db db;
  late Outbox box;
  late CashServices cash;
  late CheckedOperations repo;
  final target = _book('b2', 'Studio');
  final dir = _m('dir', Role.directeur, books: const []);
  final fin = _m('fin', Role.chargeFinances);
  final photo = Uint8List.fromList([1, 2, 3, 4]);

  Future<Map<String, dynamic>> doc(String path) async =>
      (await db.doc(path).get()).data()!;
  Future<List<int>> balances(String path) async {
    final b = await doc(path);
    return [b['balanceUsdCents'] as int, b['balanceCdfCents'] as int];
  }

  Future<List<QueryDocumentSnapshot<Map<String, dynamic>>>> docs(
    String path,
  ) async => (await db.collection(path).get()).docs;

  Future<void> seed(Operation op) async {
    await db.doc(_original).set(op.toMap());
    if (op.hasAttachment) {
      await db.doc('$_src/attachments/op1').set({
        'bytes': Blob(photo),
        'contentType': 'image/jpeg',
      });
    }
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = _Db();
    box = Outbox(await SharedPreferences.getInstance());
    cash = CashServices.fromFirestore(db, outbox: box);
    repo = CheckedOperations(
      db,
      cash.audit,
      pending: cash.pendingWrites,
      outbox: box,
    );
    for (final (path, book, usd, cdf) in [
      (_src, _book('b1', 'Caisse'), 8500, 700),
      (_dst, target, 20000, 900),
    ]) {
      await db.doc(path).set({
        ...book.toCreateMap(lastAuditId: 'a0'),
        'balanceUsdCents': usd,
        'balanceCdfCents': cdf,
      });
    }
  });

  /// L'originale compte toujours, et rien n'est tracé.
  Future<void> expectOriginalUntouched(Operation op) async {
    expect(await doc(_original), op.toMap());
    expect(await balances(_src), [8500, 700]);
    expect(await docs('workspaces/$_ws/audit'), isEmpty);
  }

  group('copyTo', () {
    test('nouvelle opération, photo comprise ; originale intacte', () async {
      final op = _op(photo: true);
      await seed(op);
      var sent = 0;
      final id = await repo.copyTo(
        _ws,
        fin,
        op,
        target: target,
        onSent: () => sent++,
      );
      expect(sent, 1);
      final copy = await doc('$_dst/operations/$id');
      expect(copy['createdAt'], isA<int>());
      expect(copy['createdAt'], greaterThan(dateToMs(op.createdAt)!));
      expect(copy..remove('createdAt'), {
        'kind': 'out',
        'title': 'Loyer',
        'currency': 'USD',
        'amountCents': 1500,
        'rateX100': 284550,
        'date': DateTime.utc(2026, 12, 5).millisecondsSinceEpoch,
        'categoryId': 'loyerLocaux',
        'note': 'Copie de « Loyer » (livre Caisse, 05/12/2026)',
        'status': 'active',
        'createdByUid': 'fin',
        'createdByName': 'Nom fin',
        'createdAsInterim': false,
        'updatedAt': null,
        'lastAuditId': null,
        'hasAttachment': true,
        'rev': 1,
        'transferId': null,
        'toCurrency': null,
        'toAmountCents': null,
      });
      expect(await repo.loadPhoto(_ws, 'b2', id), photo);
      expect(await balances(_dst), [18500, 900]);
      expect((await doc(_dst))['lastOpId'], id);
      await expectOriginalUntouched(op);
      expect(box.pending, isEmpty);
      expect(cash.pendingWrites.current, 0);
    });

    test('le Directeur copie une entrée sans photo', () async {
      final op = _op(kind: OpKind.entree);
      await seed(op);
      final id = await repo.copyTo(_ws, dir, op, target: target);
      expect(await balances(_dst), [21500, 900]);
      expect((await doc('$_dst/operations/$id'))['hasAttachment'], isFalse);
      expect(await docs('$_dst/attachments'), isEmpty);
    });

    test('photo introuvable : rien n\'est copié sans elle', () async {
      final op = _op(photo: true);
      await seed(op);
      await db.doc('$_src/attachments/op1').delete();
      await expectLater(
        repo.copyTo(_ws, fin, op, target: target),
        _says('photo'),
      );
      expect(db.commits, 0);
      expect(box.pending, isEmpty);
    });

    test('en file durable jusqu\'à la réponse, puis refusée', () async {
      final op = _op();
      await seed(op);
      final gate = Completer<void>();
      db.before = (_) => gate.future;
      final copy = repo.copyTo(_ws, fin, op, target: target);
      await pumpEventQueue();
      final e = box.pending.single;
      expect((e.bookId, e.bookName, e.byUid), ('b2', 'Studio', 'fin'));
      expect(e.label, startsWith('Copie : Sortie « Loyer » de '));
      expect(cash.pendingWrites.current, 1);
      final failed = expectLater(copy, throwsA(isA<FirebaseException>()));
      gate.completeError(_error('permission-denied'));
      await failed;
      expect(box.refused.single.opId, e.opId);
      expect(cash.pendingWrites.current, 0);
      await expectOriginalUntouched(op);
    });
  });

  group('moveTo', () {
    test('copie, puis suppression tracée ; soldes exacts', () async {
      final op = _op(photo: true);
      await seed(op);
      await repo.moveTo(_ws, fin, op, target: target);
      expect(db.commits, 2);
      final copy = (await docs('$_dst/operations')).single;
      expect(copy['amountCents'], 1500);
      expect(copy['status'], 'active');
      expect(await repo.loadPhoto(_ws, 'b2', copy.id), photo);
      expect(await balances(_dst), [18500, 900]);
      expect(await balances(_src), [10000, 700]);

      final old = await doc(_original);
      final audit = (await docs('workspaces/$_ws/audit')).single;
      expect(old['status'], 'deleted');
      expect(old['rev'], 4);
      expect(old['lastAuditId'], audit.id);
      expect(audit['action'], 'operationDeleted');
      expect(audit['bookId'], 'b1');
      expect(audit['targetId'], 'op1');
      expect(audit['detail'], startsWith('Déplacée vers « Studio »'));
      expect(audit['detail'], contains('« Loyer »'));
      expect(cash.pendingWrites.current, 0);
    });

    test('sans réponse du serveur, l\'originale n\'est pas touchée', () async {
      final op = _op();
      await seed(op);
      final gate = Completer<void>();
      db.before = (n) async {
        if (n == 1) await gate.future;
      };
      var sent = 0, done = false;
      final move = repo
          .moveTo(_ws, fin, op, target: target, onSent: () => sent++)
          .whenComplete(() => done = true);
      await pumpEventQueue();
      expect((sent, done, db.commits), (1, false, 1));
      expect(cash.pendingWrites.current, 1);
      expect(
        box.pending.single.label,
        startsWith('Déplacement (originale conservée) : Sortie « Loyer »'),
      );
      await expectOriginalUntouched(op);

      // Un second déplacement pendant l'attente ferait une seconde copie.
      await expectLater(
        repo.moveTo(_ws, fin, op, target: target),
        _says('déjà en cours de déplacement'),
      );
      expect(db.commits, 1);

      gate.complete();
      await move;
      expect(db.commits, 2);
      expect((await doc(_original))['status'], 'deleted');
    });

    test('copie refusée : aucune suppression tentée', () async {
      final op = _op();
      await seed(op);
      db.failures[1] = _error('permission-denied');
      await expectLater(
        repo.moveTo(_ws, fin, op, target: target),
        _says("l'originale est intacte"),
      );
      expect(db.commits, 1);
      expect(box.refused, hasLength(1));
      expect(await balances(_dst), [20000, 900]);
      await expectOriginalUntouched(op);
      expect(cash.pendingWrites.current, 0);

      // Le déplacement peut être refait.
      await repo.moveTo(_ws, fin, op, target: target);
      expect((await doc(_original))['status'], 'deleted');
    });

    test('copie non confirmée : aucune suppression tentée', () async {
      final op = _op();
      await seed(op);
      for (final prepare in [
        () => db.failures[1] = _error('unavailable'),
        () {
          db.failures[2] = _error('permission-denied');
          repo.check = (_, _) async => throw _error('unavailable');
        },
      ]) {
        prepare();
        final before = db.commits;
        await expectLater(
          repo.moveTo(_ws, fin, op, target: target),
          _says("n'a pas pu être confirmée"),
        );
        expect(db.commits, before + 1);
        await expectOriginalUntouched(op);
      }
      expect(box.pending, hasLength(2));
    });

    test('envoi en erreur mais copie sur le serveur : on continue', () async {
      final op = _op();
      await seed(op);
      db.failures[1] = _error('permission-denied');
      repo.check = (_, _) async => true;
      await repo.moveTo(_ws, fin, op, target: target);
      expect((await doc(_original))['status'], 'deleted');
    });

    test('suppression refusée : le message dit que la copie reste', () async {
      final op = _op();
      await seed(op);
      db.failures[2] = _error('permission-denied');
      await expectLater(
        repo.moveTo(_ws, fin, op, target: target),
        _says(_notDeleted),
      );
      expect(await docs('$_dst/operations'), hasLength(1));
      expect(await balances(_dst), [18500, 900]);
      await expectOriginalUntouched(op);
      expect(cash.pendingWrites.current, 0);
    });

    test('originale modifiée pendant la copie : pas supprimée', () async {
      final op = _op();
      await seed(op);
      db.before = (n) async {
        if (n == 1) await db.doc(_original).update({'rev': 4});
      };
      await expectLater(
        repo.moveTo(_ws, fin, op, target: target),
        _says(_notDeleted),
      );
      expect(db.commits, 1);
      expect((await doc(_original))['status'], 'active');
    });

    test('suppression sans réponse claire : non confirmée', () async {
      final op = _op();
      await seed(op);
      db.failures[2] = _error('unavailable');
      await expectLater(
        repo.moveTo(_ws, fin, op, target: target),
        _says(
          "copiée, mais la suppression de l'originale n'a pas pu être "
          'confirmée',
        ),
      );
    });

    test('réponse perdue, originale bien supprimée : réussi', () async {
      final op = _op();
      await seed(op);
      db.failures[2] = _error('permission-denied');
      db.before = (n) async {
        if (n == 2) await db.doc(_original).update({'status': 'deleted'});
      };
      await repo.moveTo(_ws, fin, op, target: target);
    });
  });

  group('refus avant toute écriture', () {
    final now = DateTime.now();
    final cases = <String, (Member, Operation, Book, String)>{
      'Caissier': (_m('cai', Role.caissier), _op(), target, 'Directeur'),
      'intérim hors période': (
        _m(
          'int',
          Role.caissierInterim,
          from: now.subtract(const Duration(days: 9)),
          until: now.subtract(const Duration(days: 2)),
        ),
        _op(),
        target,
        'Directeur',
      ),
      'livre cible archivé': (
        dir,
        _op(),
        _book('b2', 'Studio', archived: true),
        'archivé',
      ),
      'même livre': (dir, _op(), _book('b1', 'Caisse'), 'autre livre'),
      'sans accès à la cible': (
        _m('fin', Role.chargeFinances, books: const ['b1']),
        _op(),
        target,
        'accès',
      ),
      'sans accès à la source': (
        _m('fin', Role.chargeFinances, books: const ['b2']),
        _op(),
        target,
        'accès',
      ),
      'cible introuvable': (dir, _op(), _book('b9', 'Rien'), 'introuvable'),
      'change': (dir, _op(kind: OpKind.change), target, 'change'),
      'liée à un transfert': (dir, _op(transferId: 't1'), target, 'transfert'),
      'supprimée': (dir, _op(status: OpStatus.deleted), target, 'supprimée'),
    };
    cases.forEach((name, c) {
      test(name, () async {
        final (by, op, to, text) = c;
        await seed(op);
        await expectLater(repo.copyTo(_ws, by, op, target: to), _says(text));
        await expectLater(repo.moveTo(_ws, by, op, target: to), _says(text));
        expect(db.commits, 0);
        await expectOriginalUntouched(op);
        expect(box.pending, isEmpty);
        expect(box.refused, isEmpty);
        expect(cash.pendingWrites.current, 0);
      });
    });

    test('archivé ou modifié entre-temps, d\'après cet appareil', () async {
      final op = _op();
      await seed(op);
      for (final path in [_dst, _src]) {
        await db.doc(path).update({'archived': true});
        await expectLater(
          repo.moveTo(_ws, dir, op, target: target),
          _says('archivé'),
        );
        await db.doc(path).update({'archived': false});
      }
      await expectLater(
        repo.moveTo(_ws, dir, _op(rev: 2), target: target),
        _says('modifiée entre-temps'),
      );
      expect(db.commits, 0);
    });
  });
}
