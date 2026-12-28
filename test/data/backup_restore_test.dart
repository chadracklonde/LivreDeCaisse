import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/data/audit_log.dart';
import 'package:livre_de_caisse/data/backup_repository.dart';
import 'package:livre_de_caisse/data/book_repository.dart';
import 'package:livre_de_caisse/data/operation_repository.dart';
import 'package:livre_de_caisse/domain/backup.dart';
import 'package:livre_de_caisse/domain/book.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/restore.dart';
import 'package:livre_de_caisse/domain/role.dart';

import '../helpers/checked_operations.dart';
import '../helpers/import_firestore.dart';
import '../helpers/restore_fixtures.dart';

const _ws = 'w1', _root = 'workspaces/$_ws';

Member _member(Role role) => Member(
  uid: 'dir',
  displayName: 'Awa Essai',
  email: 'awa@example.org',
  role: role,
);
final _dir = _member(Role.directeur);

FirebaseException _error(String code) =>
    FirebaseException(plugin: 'cloud_firestore', code: code);

String _plain(String? s) => (s ?? '').replaceAll(RegExp('[\u00a0\u202f]'), ' ');

class _Books extends BookRepository {
  _Books(super.db, super.audit);

  Object? failure;

  @override
  Future<Book?> fromServer(String ws, String id) async {
    if (failure case final e?) throw e;
    return super.fromServer(ws, id);
  }
}

void main() {
  late ImportFirestore db;
  late CheckedOperations ops;
  late _Books books;
  late BackupRepository backups;

  setUp(() {
    db = ImportFirestore();
    final audit = AuditLog(db);
    ops = CheckedOperations(db, audit);
    books = _Books(db, audit);
    backups = BackupRepository(
      db,
      now: () => DateTime.utc(2026, 12, 25, 8),
      books: books,
      operations: ops,
    );
  });

  Future<List<QueryDocumentSnapshot<Map<String, dynamic>>>> all(
    String path,
  ) async => (await db.collection('$_root/$path').get()).docs;
  Future<List<QueryDocumentSnapshot<Map<String, dynamic>>>> lines(
    String book,
  ) => all('books/$book/operations');
  Matcher refused(Object message) => throwsA(
    isA<OperationException>().having((e) => e.messageFr, 'message', message),
  );

  /// Livre de trois lignes, dont un change : 5 $ − 10 $, 7 000 + 100 + 28 000 −
  /// 40 FC.
  final small = savedCopy(
    books: {'b1': savedBook(usd: -500, cdf: 3506000)},
    operations: {
      'b1/c': savedOp(kind: 'out', cents: 4000, day: 3),
      'b1/a': savedOp(over: {'transferId': 't1'}),
      'b1/b': savedOp(kind: 'exchange', cents: 1000, day: 2),
      'b1/z': savedOp(over: {'status': 'deleted'}),
    },
  );

  /// Copie de [n] entrées de 100 FC.
  Backup many(int n) => savedCopy(
    books: {'b1': savedBook(cdf: 700000 + n * 10000)},
    operations: {
      for (var i = 0; i < n; i++) 'b1/o${'$i'.padLeft(5, '0')}': savedOp(),
    },
  );

  group('livre neuf', () {
    test("ouverture d'origine, lignes dans l'ordre, solde retrouvé", () async {
      await db.doc('$_root/books/b1').set(savedBook(name: 'Caisse en cours'));
      await db.doc('$_root/books/b1/operations/a').set(savedOp());
      final progress = <(int, int)>[];
      final r = await backups.restoreBook(
        _ws,
        _dir,
        small,
        'b1',
        onProgress: (done, total) => progress.add((done, total)),
      );
      expect((r.added, r.alreadyThere, r.deleted), (3, 0, 1));
      expect(r.stopped, isNull);
      expect(r.balanceProblem, isNull);
      expect(progress, [(0, 3), (1, 3), (2, 3), (3, 3)]);
      final book = (await db.doc('$_root/books/${r.bookId}').get()).data()!;
      expect(book['name'], 'Caisse (restauré)');
      expect(book['type'], 'caisseEspeces');
      expect(book['openingUsdCents'], 500);
      expect(book['openingCdfCents'], 700000);
      expect(book['balanceUsdCents'], -500);
      expect(book['balanceCdfCents'], 3506000);
      final saved = await lines(r.bookId)
        ..sort(
          (a, b) => (a['createdAt'] as int).compareTo(b['createdAt'] as int),
        );
      expect([for (final d in saved) d.id], ['rs_a', 'rs_b', 'rs_c']);
      expect({for (final d in saved) d['createdAt']}, hasLength(3));
      expect(saved.first['transferId'], isNull);
      // Le livre en cours n'a pas bougé.
      expect(
        (await db.doc('$_root/books/b1').get()).data(),
        savedBook(name: 'Caisse en cours'),
      );
      expect((await lines('b1')).single.data(), savedOp());
      final entry = (await all('audit'))
          .singleWhere((d) => d['action'] == 'operationsImported');
      expect(
        entry['detail'],
        'Restauration de « Caisse » du 24/12/2026 à 10:05',
      );
      expect(entry['bookId'], r.bookId);
    });

    test('solde différent de la sauvegarde : dit', () async {
      final r = await backups.restoreBook(
        _ws,
        _dir,
        savedCopy(
          books: {'b1': savedBook(cdf: 800000)},
          operations: {'b1/a': savedOp()},
        ),
        'b1',
      );
      expect(r.stopped, isNull);
      expect(
        _plain(r.balanceProblem),
        r'Le solde obtenu (5,00 $ et 7 100 FC) diffère de celui de la '
        r'sauvegarde (5,00 $ et 8 000 FC).',
      );
    });

    test('solde illisible à la fin : dit, pas tenu pour bon', () async {
      books.failure = _error('unavailable');
      final r = await backups.restoreBook(_ws, _dir, small, 'b1');
      expect(r.added, 3);
      expect(r.stopped, isNull);
      expect(r.balanceProblem, contains("n'a pas pu être relu"));
    });

    test('réservé au Directeur ; rien n\'est écrit', () async {
      await expectLater(
        backups.restoreBook(_ws, _member(Role.chargeFinances), small, 'b1'),
        refused('Seul le Directeur peut restaurer un livre.'),
      );
      expect(await all('books'), isEmpty);
    });

    test('une ligne que les règles refuseraient : rien n\'est créé', () async {
      await expectLater(
        backups.restoreBook(
          _ws,
          _dir,
          savedCopy(
            operations: {
              'b1/a': savedOp(),
              'b1/b': savedOp(title: 'Mauvaise', cents: 0),
            },
          ),
          'b1',
        ),
        refused(contains('« Mauvaise »')),
      );
      await expectLater(
        backups.restoreBook(_ws, _dir, small, 'absent'),
        refused(contains("n'est pas dans cette sauvegarde")),
      );
      expect(await all('books'), isEmpty);
      expect(await all('audit'), isEmpty);
    });
  });

  group('arrêt et reprise', () {
    test('arrêt à la 700e ligne, reprise sans doublon', () async {
      final b = many(720);
      // 1 : le journal ; les suivantes, une ligne chacune.
      db.beforeCommit = () async {
        if (db.transactions > 700) throw _error('unavailable');
      };
      ops.check = (_, _) async => throw _error('unavailable');
      final first = await backups.restoreBook(_ws, _dir, b, 'b1');
      expect(first.added, 699);
      expect(first.stopped, contains("n'a pas pu être vérifiée"));
      expect(first.balanceProblem, isNull);
      db.beforeCommit = null;
      ops.check = null;

      final target = (await backups.restoreTargets(_ws, b, 'b1')).single;
      expect((target.book.id, target.already), (first.bookId, 699));
      expect(target.otherCopy, isNull);
      final later = Backup(
        at: b.at.add(const Duration(hours: 1)),
        byName: b.byName,
        withPhotos: false,
        collections: b.collections,
      );
      expect(
        (await backups.restoreTargets(_ws, later, 'b1')).single.otherCopy,
        '24/12/2026 à 10:05',
      );
      final before = db.transactions;
      final again = await backups.restoreBook(
        _ws,
        _dir,
        b,
        'b1',
        intoBookId: first.bookId,
      );
      expect((again.added, again.alreadyThere), (21, 699));
      expect(again.stopped, isNull);
      expect(again.balanceProblem, isNull);
      expect(db.transactions - before, 22);
      expect(await lines(first.bookId), hasLength(720));
      expect(await all('books'), hasLength(1));

      // Une troisième fois : plus rien à écrire, pas même au journal.
      final last = await backups.restoreBook(
        _ws,
        _dir,
        b,
        'b1',
        intoBookId: first.bookId,
      );
      expect((last.added, last.alreadyThere), (0, 720));
      expect(db.transactions - before, 22);
    });

    test('réponse perdue : la ligne compte une fois', () async {
      db.afterCommit = () async {
        if (db.transactions == 3) throw _error('unavailable');
      };
      final r = await backups.restoreBook(_ws, _dir, small, 'b1');
      expect(r.stopped, isNull);
      expect(r.balanceProblem, isNull);
      expect(r.added + r.alreadyThere, 3);
      expect(await lines(r.bookId), hasLength(3));
    });

    test('pourquoi elle s\'arrête', () async {
      for (final (code, why) in [
        ('resource-exhausted', importQuotaMessage),
        (
          'permission-denied',
          'Le serveur a refusé « Don fictif » du 02/11/2026.',
        ),
        ('unavailable', 'Connexion interrompue.'),
      ]) {
        db.transactions = 0;
        db.beforeCommit = () async {
          if (db.transactions > 2) throw _error(code);
        };
        final r = await backups.restoreBook(_ws, _dir, small, 'b1');
        expect((r.added, r.stopped), (1, why));
      }
    });

    test('demandé : arrêt avant la ligne suivante', () async {
      var asked = 0;
      final r = await backups.restoreBook(
        _ws,
        _dir,
        small,
        'b1',
        proceed: () => ++asked <= 2,
      );
      expect(r.added, 2);
      expect(r.stopped, 'Restauration interrompue.');
    });

    test('journal refusé : aucune ligne, le livre vide est repris', () async {
      for (final (code, why) in [
        (
          'permission-denied',
          "Le serveur refuse l'import : ses règles ne sont pas à jour. "
              "Prévenez la personne qui gère l'application.",
        ),
        (
          'unavailable',
          "L'import n'a pas pu commencer. Vérifiez la connexion.",
        ),
        ('resource-exhausted', importQuotaMessage),
      ]) {
        db.beforeCommit = () => throw _error(code);
        final r = await backups.restoreBook(_ws, _dir, small, 'b1');
        expect((r.added, r.stopped), (0, why));
        db.beforeCommit = null;
        final target = (await backups.restoreTargets(_ws, small, 'b1')).single;
        expect((target.book.id, target.already), (r.bookId, 0));
        await db.doc('$_root/books/${r.bookId}').delete();
      }
    });

    test('plus que la part d\'un jour : elle s\'arrête', () async {
      final r = await backups.restoreBook(
        _ws,
        _dir,
        many(12),
        'b1',
        perDay: 10,
      );
      expect(r.added, 10);
      expect(r.stopped, importQuotaMessage);
      expect(restorePerDay * 2, lessThan(20000));
    });
  });

  group('destinations', () {
    Future<void> put(
      String id, {
      String name = 'Caisse (restauré)',
      Map<String, Object?> over = const {},
      List<String> ids = const [],
    }) async {
      await db.doc('$_root/books/$id').set({...savedBook(name: name), ...over});
      for (final op in ids) {
        await db.doc('$_root/books/$id/operations/$op').set(savedOp());
      }
    }

    test('seulement un livre commencé par cette restauration', () async {
      await put('bon', ids: ['rs_a']);
      await put('renomme', name: 'Ancienne caisse', ids: ['rs_a', 'rs_b']);
      await put('vide');
      await put('videAutre', name: 'Autre');
      await put('saisie', ids: ['rs_a', 'autoId']);
      await put('cashbook', ids: ['cb_a']);
      await put('autreLivre', ids: ['rs_a', 'rs_inconnue']);
      await put('supprimee', ids: ['rs_z']);
      await put('archive', over: {'archived': true}, ids: ['rs_a']);
      await put('ouverture', over: {'openingCdfCents': 1}, ids: ['rs_a']);
      await put('b1');
      final targets = await backups.restoreTargets(_ws, small, 'b1');
      expect(
        {for (final t in targets) t.book.id: t.already},
        {'bon': 1, 'renomme': 2, 'vide': 0},
      );
      for (final id in [
        'b1',
        'saisie',
        'cashbook',
        'autreLivre',
        'archive',
        'absent',
      ]) {
        await expectLater(
          backups.restoreBook(_ws, _dir, small, 'b1', intoBookId: id),
          refused(contains('ne peut pas recevoir')),
        );
      }
      expect(db.transactions, 0);
    });
  });

  group('restoreMissing', () {
    const client = {
      'name': 'Église Fictive',
      'address': 'Kindu',
      'phone': '',
      'kind': 'customer',
    };
    const article = {
      'designation': 'Spot',
      'unit': '',
      'unitPriceCents': 500,
      'currency': 'USD',
    };
    const settings = {
      'showWordsDefault': false,
      'strikeEmptyRows': true,
      'signOffLabel': 'Pour essai',
    };
    const profile = {'legalName': 'Radio Essai', 'city': 'Kindu'};
    final copy = savedCopy(
      others: {
        'clients/c1': client,
        'clients/c2': {...client, 'name': 'Bo Fictif'},
        'articles/a1': article,
        'docSettings/main': settings,
        'organization/main': profile,
        'branding/logo': {'data': 'QUJD', 'updatedAt': 1},
      },
    );

    test('tout manque : tout revient, au même identifiant', () async {
      expect(await backups.restoreMissing(_ws, _dir, copy), 6);
      expect((await db.doc('$_root/clients/c1').get()).data(), client);
      expect((await db.doc('$_root/articles/a1').get()).data(), article);
      expect((await db.doc('$_root/docSettings/main').get()).data(), settings);
      expect((await db.doc('$_root/organization/main').get()).data(), profile);
      expect((await db.doc('$_root/branding/logo').get()).data(), {
        'data': 'QUJD',
        'updatedAt': 1,
      });
      expect(await backups.restoreMissing(_ws, _dir, copy), 0);
    });

    test('ce qui existe ne change pas', () async {
      final kept = {
        'clients/x': {...client, 'name': ' ÉGLISE fictive ', 'phone': '1'},
        // Le même, renommé depuis.
        'clients/c2': {...client, 'name': 'Bo Renommé'},
        'articles/y': {...article, 'designation': 'SPOT', 'currency': 'CDF'},
        'docSettings/main': {...settings, 'signOffLabel': 'Autre'},
        'organization/main': {'legalName': 'Radio du jour'},
      };
      for (final MapEntry(:key, :value) in kept.entries) {
        await db.doc('$_root/$key').set(value);
      }
      expect(await backups.restoreMissing(_ws, _dir, copy), 0);
      for (final MapEntry(:key, :value) in kept.entries) {
        expect((await db.doc('$_root/$key').get()).data(), value);
      }
      expect(await all('clients'), hasLength(2));
      expect(await all('articles'), hasLength(1));
      // La signature d'un autre n'irait pas avec le profil du jour.
      expect(await all('branding'), isEmpty);
    });

    test('illisible : le reste revient, puis c\'est dit', () async {
      await expectLater(
        backups.restoreMissing(
          _ws,
          _dir,
          savedCopy(
            others: {
              'clients/c0': {'name': 'Sans adresse'},
              'clients/c1': client,
            },
          ),
        ),
        refused(
          "Éléments ajoutés : 1. D'autres sont illisibles dans la sauvegarde "
          "et n'ont pas été repris : 1.",
        ),
      );
      expect((await all('clients')).single.id, 'c1');
    });

    test('réservé au Directeur', () async {
      await expectLater(
        backups.restoreMissing(_ws, _member(Role.chargeFinances), copy),
        refused('Seul le Directeur peut reprendre une sauvegarde.'),
      );
      expect(await all('clients'), isEmpty);
    });
  });
}
