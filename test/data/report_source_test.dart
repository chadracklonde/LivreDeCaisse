import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:livre_de_caisse/data/audit_log.dart';
import 'package:livre_de_caisse/data/book_repository.dart';
import 'package:livre_de_caisse/data/operation_repository.dart';
import 'package:livre_de_caisse/data/report_source.dart';
import 'package:livre_de_caisse/domain/book.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/operation.dart';
import 'package:livre_de_caisse/domain/report.dart';
import 'package:livre_de_caisse/domain/role.dart';

import '../helpers/scripted_firestore.dart';

const _ws = 'w1';
const _bookPath = 'workspaces/w1/books/b1';
const _opsPath = '$_bookPath/operations';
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

ReportSource _source(FirebaseFirestore db) {
  final audit = AuditLog(db);
  return ReportSource(
    OperationRepository(db, audit),
    BookRepository(db, audit),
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

      final r = await _source(fake)
          .load(_ws, _m(Role.directeur, []), 'b1', mars);
      expect(r.totals[_usd]!.openingCents, 580);
      expect(r.totals[_usd]!.closingCents, 600);
      expect(r.deletedCount, 1);
      expect(r.partial, isFalse);
    },
  );
}
