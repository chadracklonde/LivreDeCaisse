import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:livre_de_caisse/data/audit_log.dart';
import 'package:livre_de_caisse/data/book_repository.dart';
import 'package:livre_de_caisse/data/directory_repository.dart';
import 'package:livre_de_caisse/data/document_repository.dart';
import 'package:livre_de_caisse/data/operation_repository.dart';
import 'package:livre_de_caisse/data/organization_repository.dart';
import 'package:livre_de_caisse/data/payment_repository.dart';
import 'package:livre_de_caisse/data/pending_writes.dart';
import 'package:livre_de_caisse/data/receipt_repository.dart';
import 'package:livre_de_caisse/data/report_source.dart';
import 'package:livre_de_caisse/data/verification_repository.dart';
import 'package:livre_de_caisse/domain/book.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/operation.dart';
import 'package:livre_de_caisse/domain/report.dart';
import 'package:livre_de_caisse/domain/role.dart';

import '../domain/doc_fixtures.dart' as docs;
import '../domain/payment_fixtures.dart';
import '../domain/receipt_fixtures.dart';
import '../helpers/scripted_firestore.dart';

const _ws = 'w1';
const _bookPath = 'workspaces/w1/books/b1';
const _opsPath = '$_bookPath/operations';
const _docsPath = 'workspaces/w1/documents';
const _paysPath = 'workspaces/w1/payments';
const _receiptsPath = 'workspaces/w1/receipts';
const _usd = Currency.usd;

Member _m(Role role, [List<String> bookIds = const ['b1']]) => Member(
  uid: 'u',
  displayName: 'Awa',
  email: 'awa@radio.cd',
  role: role,
  bookIds: bookIds,
);

JsonMap _book(int usdCents) => {
  ...Book(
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
  ).toCreateMap(lastAuditId: 'a'),
  'balanceUsdCents': usdCents,
};

JsonMap _op(int amount, DateTime date, {OpStatus status = OpStatus.active}) =>
    Operation(
      id: '',
      bookId: 'b1',
      kind: OpKind.entree,
      title: 'Vente',
      currency: _usd,
      amountCents: amount,
      rateX100: 280000,
      date: date,
      categoryId: 'ventesRecettes',
      note: '',
      status: status,
      createdByUid: 'u',
      createdByName: 'Awa',
      createdAt: date,
      createdAsInterim: false,
      updatedAt: null,
      lastAuditId: null,
      hasAttachment: false,
      rev: 1,
      transferId: null,
      toCurrency: null,
      toAmountCents: null,
    ).toMap();

FirebaseException _error(String code) =>
    FirebaseException(plugin: 'cloud_firestore', code: code);

PaymentRepository _payments(FirebaseFirestore db) => PaymentRepository(
  db,
  PendingWrites(),
  operations: OperationRepository(db, AuditLog(db)),
  verifications: VerificationRepository(db, AuditLog(db), PendingWrites()),
);

ReportSource _source(FirebaseFirestore db) {
  final audit = AuditLog(db);
  final directory = DirectoryRepository(db);
  return ReportSource(
    OperationRepository(db, audit),
    BookRepository(db, audit),
    documents: DocumentRepository(db, audit, directory),
    payments: _payments(db),
    receipts: ReceiptRepository(
      db,
      audit,
      PendingWrites(),
      null,
      directory: directory,
      verifications: VerificationRepository(db, audit, PendingWrites()),
      organizations: OrganizationRepository(db),
    ),
  );
}

void main() {
  final mars = ReportPeriod.month(2026, 3);
  final fin = _m(Role.chargeFinances);
  final day = DateTime.utc(2026, 3, 5);

  late ScriptedFirestore db;
  setUp(() => db = ScriptedFirestore());

  /// Lectures faites : `livre serveur`, `opérations cache`…
  List<String> reads() => [
    for (final (path, source) in db.gets)
      '${path == _opsPath ? 'opérations' : 'livre'} '
          '${source == Source.server ? 'serveur' : 'cache'}',
  ];

  /// Le serveur rend ces soldes l'un après l'autre, et toujours [ops].
  void balances(List<int> cents, Map<String, JsonMap> ops) {
    var i = 0;
    db.onGet = (path, _) => path == _opsPath ? ops : _book(cents[i++]);
  }

  const once = ['livre serveur', 'opérations serveur', 'livre serveur'];

  group('ReportSource', () {
    test('le solde ne bouge pas : une seule lecture, rapport sûr', () async {
      balances([100, 100], {'o1': _op(20, day)});
      final r = await _source(db).load(_ws, fin, 'b1', mars);
      expect(r.partial, isFalse);
      expect(r.totals[_usd]!.openingCents, 80);
      expect(r.totals[_usd]!.closingCents, 100);
      expect(reads(), once);
    });

    test('le solde bouge pendant la lecture : une seconde lecture', () async {
      balances([100, 120, 120, 120], {'o1': _op(20, day)});
      final r = await _source(db).load(_ws, fin, 'b1', mars);
      expect(r.partial, isFalse);
      expect(r.book.balanceUsdCents, 120);
      expect(r.totals[_usd]!.openingCents, 100);
      expect(reads(), [...once, ...once]);
    });

    test('il bouge encore : rapport partiel', () async {
      balances([100, 120, 120, 140], {'o1': _op(20, day)});
      final r = await _source(db).load(_ws, fin, 'b1', mars);
      expect(r.partial, isTrue);
      expect(r.book.balanceUsdCents, 140);
      expect(reads(), [...once, ...once]);
    });

    test('solde égal mais autre dernière opération : tout est relu', () async {
      // +50 puis suppression, autour de la lecture des opérations.
      for (final (ids, partial) in [
        (['o1', 'o2', 'o2', 'o2'], false),
        (['o1', 'o2', 'o2', 'o3'], true),
        ([null, 'o1', 'o1', 'o2'], true),
      ]) {
        db.gets.clear();
        var i = 0;
        db.onGet = (path, _) => path == _opsPath
            ? {'o1': _op(20, day)}
            : {..._book(100), 'lastOpId': ?ids[i++]};
        final r = await _source(db).load(_ws, fin, 'b1', mars);
        expect(r.partial, partial, reason: '$ids');
        expect(reads(), [...once, ...once], reason: '$ids');
      }
    });

    test('hors ligne : d\'après le cache, partiel', () async {
      db.onGet = (path, source) {
        if (source == Source.server) throw _error('unavailable');
        return path == _opsPath ? {'o1': _op(20, day)} : _book(100);
      };
      final r = await _source(db).load(_ws, fin, 'b1', mars);
      expect(r.partial, isTrue);
      expect(r.totals[_usd]!.openingCents, 80);
      // Livre et opérations viennent du même endroit.
      expect(reads(), ['livre serveur', 'opérations cache', 'livre cache']);
    });

    test('hors ligne sans cache : refus expliqué', () async {
      // Le vrai cache rend une liste vide pour une collection jamais reçue, et
      // lève `unavailable` pour un document.
      db.onGet = (path, source) => path == _opsPath && source == Source.cache
          ? <String, JsonMap>{}
          : throw _error('unavailable');
      await expectLater(
        _source(db).load(_ws, fin, 'b1', mars),
        throwsA(
          isA<OperationException>().having(
            (e) => e.messageFr,
            'messageFr',
            'Ce rapport demande une connexion : cet appareil n\'a pas ce livre.',
          ),
        ),
      );
    });

    test('réseau perdu entre deux lectures : partiel', () async {
      for (final lost in ['opérations serveur', 'livre serveur']) {
        db.gets.clear();
        db.onGet = (path, source) {
          if (reads().length > 1 && source == Source.server) {
            if (reads().last == lost) throw _error('unavailable');
          }
          return path == _opsPath ? {'o1': _op(20, day)} : _book(100);
        };
        final r = await _source(db).load(_ws, fin, 'b1', mars);
        expect(r.partial, isTrue, reason: lost);
        expect(r.totals[_usd]!.openingCents, 80, reason: lost);
        expect(reads().last, contains('cache'), reason: lost);
      }
    });

    testWidgets('serveur muet : le cache après 15 secondes', (tester) async {
      db.onGet = (path, source) => source == Source.server
          ? Completer<Object?>().future
          : path == _opsPath
          ? {'o1': _op(20, day)}
          : _book(100);
      BookReport? r;
      unawaited(
        _source(db).load(_ws, fin, 'b1', mars).then((value) => r = value),
      );
      await tester.pump(const Duration(seconds: 14));
      expect(r, isNull);
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(r?.partial, isTrue);
    });

    test('écriture en attente sur cet appareil : partiel', () async {
      db.getPending = true;
      db.onGet = (path, _) =>
          path == _opsPath ? {'o1': _op(20, day)} : _book(100);
      final r = await _source(db).load(_ws, fin, 'b1', mars);
      expect(r.partial, isTrue);
      expect(r.totals[_usd]!.closingCents, 100);
      // Le serveur répond : ses opérations sont plus complètes que le cache.
      expect(reads(), ['livre serveur', 'opérations serveur', 'livre cache']);
    });

    test('opérations en attente d\'envoi : partiel', () async {
      db.queryPending = true;
      db.onGet = (path, _) =>
          path == _opsPath ? {'o1': _op(20, day)} : _book(100);
      final l = await OperationRepository(
        db,
        AuditLog(db),
      ).readSince(_ws, 'b1', mars.from);
      expect(l.fromCache, isTrue);
      db.gets.clear();
      final r = await _source(db).load(_ws, fin, 'b1', mars);
      expect(r.partial, isTrue);
      // Le livre du cache compte aussi l'écriture en attente.
      expect(reads(), ['livre serveur', 'opérations serveur', 'livre cache']);
    });

    test('livre illisible : refus expliqué', () async {
      for (final bad in [
        {..._book(100), 'type': 'zzz'},
        {..._book(100)}..remove('name'),
      ]) {
        for (final offline in [false, true]) {
          db.onGet = (path, source) {
            if (offline && source == Source.server) throw _error('unavailable');
            return path == _opsPath ? <String, JsonMap>{} : bad;
          };
          await expectLater(
            _source(db).load(_ws, fin, 'b1', mars),
            throwsA(
              isA<OperationException>().having(
                (e) => e.messageFr,
                'messageFr',
                'Ce livre n\'a pas pu être lu. Mettez l\'application à jour, '
                    'puis réessayez.',
              ),
            ),
          );
        }
      }
    });

    test('opération illisible : partiel', () async {
      balances(
        [100, 100],
        {
          'o1': _op(20, day),
          'o2': {..._op(5, day), 'kind': 'zzz'},
        },
      );
      final r = await _source(db).load(_ws, fin, 'b1', mars);
      expect(r.partial, isTrue);
      expect(r.rows, hasLength(1));
    });

    test('refus du serveur : jamais remplacé par le cache', () async {
      for (final refused in [_bookPath, _opsPath]) {
        db.gets.clear();
        db.onGet = (path, source) {
          if (path == refused && source == Source.server) {
            throw _error('permission-denied');
          }
          return path == _opsPath ? <String, JsonMap>{} : _book(100);
        };
        await expectLater(
          _source(db).load(_ws, fin, 'b1', mars),
          throwsA(
            isA<FirebaseException>().having(
              (e) => e.code,
              'code',
              'permission-denied',
            ),
          ),
        );
        expect(reads().where((r) => r.contains('cache')), isEmpty);
      }
    });

    test('livre inexistant', () async {
      db.onGet = (_, _) => null;
      await expectLater(
        _source(db).load(_ws, fin, 'b1', mars),
        throwsA(isA<OperationException>()),
      );
      expect(reads(), ['livre serveur']);
    });

    test('sans droit : aucune lecture', () async {
      await expectLater(
        _source(db).load(_ws, _m(Role.caissier), 'b1', mars),
        throwsA(
          isA<OperationException>().having(
            (e) => e.messageFr,
            'messageFr',
            'Les rapports sont réservés au Directeur et au Chargé des '
                'finances.',
          ),
        ),
      );
      // Droit d'exporter, mais livre fermé : le cache ne doit rien montrer.
      await expectLater(
        _source(db).load(_ws, _m(Role.chargeFinances, ['b2']), 'b1', mars),
        throwsA(isA<OperationException>()),
      );
      expect(db.gets, isEmpty);
    });
  });

  group('loadDocuments', () {
    final december = ReportPeriod.month(2026, 12);
    const paths = [_docsPath, _paysPath, _receiptsPath];

    /// Une facture, son paiement et son reçu.
    Map<String, JsonMap> one(String path) => switch (path) {
      _docsPath => {'d1': docs.doc().toMap()},
      _paysPath => {'p1': pay().toMap()},
      _ => {'p1-1': receipt().toMap()},
    };

    test('tout vient du serveur : rapport sûr', () async {
      db.onGet = (path, _) => one(path);
      final r = await _source(db).loadDocuments(_ws, fin, december);
      expect(r.partial, isFalse);
      expect(r.invoiceTotals[_usd], (invoiced: 10000, paid: 5000, due: 5000));
      expect(r.receiptTotals[_usd], 5000);
      expect(
        db.gets,
        unorderedEquals([for (final p in paths) (p, Source.server)]),
      );
    });

    test('une des trois lectures vient du cache : partiel', () async {
      for (final lost in paths) {
        db.gets.clear();
        db.onGet = (path, source) => path == lost && source == Source.server
            ? throw _error('unavailable')
            : one(path);
        final r = await _source(db).loadDocuments(_ws, fin, december);
        expect(r.partial, isTrue, reason: lost);
        expect(r.invoices, hasLength(1), reason: lost);
        expect(r.receipts, hasLength(1), reason: lost);
        expect(db.gets, contains((lost, Source.cache)));
      }
    });

    test('écriture en attente ou pièce illisible : partiel', () async {
      db.queryPending = true;
      db.onGet = (path, _) => one(path);
      expect(
        (await _source(db).loadDocuments(_ws, fin, december)).partial,
        isTrue,
      );
      db.queryPending = false;
      for (final bad in paths) {
        db.onGet = (path, _) => {
          ...one(path),
          if (path == bad) 'x': <String, dynamic>{'zzz': 1},
        };
        final r = await _source(db).loadDocuments(_ws, fin, december);
        expect(r.partial, isTrue, reason: bad);
      }
    });

    test('refus du serveur : jamais remplacé par le cache', () async {
      for (final refused in paths) {
        db.gets.clear();
        db.onGet = (path, _) =>
            path == refused ? throw _error('permission-denied') : one(path);
        await expectLater(
          _source(db).loadDocuments(_ws, fin, december),
          throwsA(isA<FirebaseException>()),
        );
        expect(db.gets.where((g) => g.$2 == Source.cache), isEmpty);
      }
    });

    test('sans livre ou sans droit : aucune lecture', () async {
      for (final (me, message) in [
        (_m(Role.chargeFinances, []), 'Aucun livre ne vous est attribué.'),
        (
          _m(Role.caissier),
          'Les rapports sont réservés au Directeur et au Chargé des finances.',
        ),
      ]) {
        await expectLater(
          _source(db).loadDocuments(_ws, me, december),
          throwsA(
            isA<OperationException>().having(
              (e) => e.messageFr,
              'messageFr',
              message,
            ),
          ),
        );
      }
      expect(db.gets, isEmpty);
    });

    test('readForDocs : 30 factures par requête au plus', () async {
      db.onGet = (_, _) => <String, JsonMap>{};
      final repo = _payments(db);
      final ids = [for (var i = 0; i < 65; i++) 'd$i'];
      expect((await repo.readForDocs(_ws, ids)).fromCache, isFalse);
      expect(db.gets, hasLength(3));
      expect(db.whereIns.map((l) => l.length), [30, 30, 5]);
      expect(db.whereIns.expand((l) => l), ids);

      db.gets.clear();
      final none = await repo.readForDocs(_ws, []);
      expect(none.value, isEmpty);
      expect(none.fromCache, isFalse);
      expect(db.gets, isEmpty);
    });

    test('bornes de la période, et 151 reçus sans plafond', () async {
      final fake = FakeFirebaseFirestore();
      for (var i = 0; i < 151; i++) {
        await fake.doc('$_receiptsPath/r$i-1').set(receipt().toMap());
      }
      for (final (id, date) in [
        ('novembre', docs.day(2026, 11, 30)),
        ('premier', docs.day(2026, 12, 1)),
        ('dernier', docs.day(2026, 12, 31)),
        ('janvier', docs.day(2027, 1, 1)),
      ]) {
        await fake.doc('$_docsPath/$id').set(docs.doc(dateMs: date).toMap());
        await fake.doc('$_receiptsPath/$id').set(receipt(dateMs: date).toMap());
      }
      // Encaissé après la période : la facture est payée quand même.
      await fake
          .doc('$_paysPath/p1')
          .set(pay(docId: 'premier', dateMs: docs.day(2027, 2, 1)).toMap());
      final invoices = await DocumentRepository(
        fake,
        AuditLog(fake),
        DirectoryRepository(fake),
      ).readPeriod(_ws, december.from, december.end);
      expect(invoices.value.map((d) => d.id), ['premier', 'dernier']);

      final r = await _source(fake)
          .loadDocuments(_ws, _m(Role.directeur, []), december);
      expect(r.receipts, hasLength(153));
      expect(r.invoices.map((i) => i.settlement.creditedCents), [5000, 0]);
      expect(r.partial, isFalse);
    });
  });

  test(
    'readSince : dès le début, sans borne haute, supprimées comprises',
    () async {
      final fake = FakeFirebaseFirestore();
      await fake.doc(_bookPath).set(_book(1000));
      for (final MapEntry(key: id, value: data) in {
        'futur': _op(400, DateTime.utc(2031)),
        'avant': _op(1, DateTime.utc(2026, 2, 28)),
        'premier': _op(20, DateTime.utc(2026, 3)),
        'supprimee': _op(50, day, status: OpStatus.deleted),
      }.entries) {
        await fake.doc('$_opsPath/$id').set(data);
      }
      final l = await OperationRepository(
        fake,
        AuditLog(fake),
      ).readSince(_ws, 'b1', mars.from);
      expect(l.value.map((o) => o.id), ['premier', 'supprimee', 'futur']);
      expect(l.fromCache, isFalse);
      // Le compte demandé avant de lire porte sur les mêmes opérations.
      await fake
          .doc('workspaces/w1/books/b2/operations/autre')
          .set(_op(5, day));
      expect(await _source(fake).countOperations(_ws, ['b1'], mars), 3);
      expect(await _source(fake).countOperations(_ws, ['b1', 'b2'], mars), 4);

      final r = await _source(fake)
          .load(_ws, _m(Role.directeur, []), 'b1', mars);
      expect(r.totals[_usd]!.openingCents, 580);
      expect(r.totals[_usd]!.closingCents, 600);
      expect(r.deletedCount, 1);
      expect(r.partial, isFalse);
    },
  );
}
