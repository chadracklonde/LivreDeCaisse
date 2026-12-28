import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/data/backup_repository.dart';
import 'package:livre_de_caisse/data/operation_repository.dart'
    show OperationException;
import 'package:livre_de_caisse/domain/backup.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/role.dart';

import '../helpers/server_copy_firestore.dart';

Member _member(Role role, {MemberStatus status = MemberStatus.active}) =>
    Member(
      uid: 'awa',
      displayName: 'Awa Essai',
      email: 'awa@example.org',
      role: role,
      status: status,
    );

final _director = _member(Role.directeur);

void main() {
  const root = 'workspaces/w1';
  late FakeFirebaseFirestore base;
  late ServerCopyFirestore db;
  late BackupRepository backups;

  setUp(() {
    base = FakeFirebaseFirestore();
    db = ServerCopyFirestore(base);
    backups = BackupRepository(db, now: () => DateTime.utc(2026, 12, 24, 9));
  });

  Future<void> put(String path, [Map<String, Object?> data = const {}]) =>
      base.doc('$root/$path').set({...data});

  Future<void> fill() async {
    await put('books/b1', {'name': 'Caisse', 'balanceCents': 300});
    await put('books/b2', {'name': 'Banque', 'balanceCents': 0});
    await put('books/b1/operations/o1', {'amountCents': 300});
    await put('books/b2/debts/d1', {'amountCents': 50});
    await put('books/b1/attachments/o1', {'data': 'QUJD'});
    await put('clients/c1', {'name': 'Client Essai'});
    await put('invites/ABCD', {'role': 'caissier'});
  }

  Matcher refused(Object message) => throwsA(
    isA<OperationException>().having((e) => e.messageFr, 'message', message),
  );

  test('toutes les collections, vides comprises, sans les photos', () async {
    await fill();
    final b = await backups.read('w1', _director, photos: false);
    expect(b.at, DateTime.utc(2026, 12, 24, 9));
    expect(b.byName, 'Awa Essai');
    expect(b.withPhotos, isFalse);
    expect(b.collections.keys, {
      ...backupCollections,
      ...backupBookCollections,
    });
    expect(b.collections['books']!.map((d) => d.path), [
      'books/b1',
      'books/b2',
    ]);
    expect(b.collections['operations']!.single.path, 'books/b1/operations/o1');
    expect(b.collections['operations']!.single.data, {'amountCents': 300});
    expect(b.collections['debts']!.single.path, 'books/b2/debts/d1');
    expect(b.collections['clients']!.single.data, {'name': 'Client Essai'});
    expect(b.collections['audit'], isEmpty);
    expect(db.pages.map((p) => p.path), isNot(contains('$root/invites')));
    expect(
      db.pages.map((p) => p.path),
      isNot(contains('$root/books/b1/attachments')),
    );
  });

  test("le code d'invitation d'une fiche membre n'est pas copié", () async {
    await put('members/cai', {'displayName': 'Bo', 'inviteCode': 'ABCD'});
    await put('clients/c1', {'inviteCode': 'gardé ailleurs'});
    final b = await backups.read('w1', _director, photos: false);
    expect(b.collections['members']!.single.data, {'displayName': 'Bo'});
    expect(b.collections['clients']!.single.data, hasLength(1));
  });

  test('photos demandées : copiées, par petites pages', () async {
    await fill();
    final b = await backups.read('w1', _director, photos: true);
    expect(b.withPhotos, isTrue);
    expect(
      b.collections['attachments']!.single.path,
      'books/b1/attachments/o1',
    );
    final page = db.pages.firstWhere((p) => p.path.endsWith('/attachments'));
    expect(page.limit, lessThan(500));
  });

  test('1 203 opérations : toutes, une fois, au serveur, par 500', () async {
    await put('books/b1', {'name': 'Caisse'});
    for (var i = 0; i < 1203; i++) {
      await put('books/b1/operations/o${'$i'.padLeft(4, '0')}', {'n': i});
    }
    final progress = <(int, int)>[];
    final b = await backups.read(
      'w1',
      _director,
      photos: false,
      onProgress: (done, total) => progress.add((done, total)),
    );
    final docs = b.collections['operations']!;
    expect(docs, hasLength(1203));
    expect({for (final d in docs) d.data['n']}, hasLength(1203));
    final pages = db.pages
        .where((p) => p.path == '$root/books/b1/operations')
        .toList();
    expect(pages, hasLength(3));
    expect(pages.map((p) => p.limit), everyElement(500));
    expect(db.pages.map((p) => p.source), everyElement(Source.server));
    expect(progress.first.$1, lessThan(1204));
    expect(progress.map((p) => p.$2), everyElement(1204));
    expect(progress.last, (1204, 1204));
  });

  test('exactement 500 documents : la page suivante est demandée', () async {
    for (var i = 0; i < 500; i++) {
      await put('clients/c${'$i'.padLeft(3, '0')}');
    }
    final b = await backups.read('w1', _director, photos: false);
    expect(b.collections['clients'], hasLength(500));
    expect(db.pages.where((p) => p.path == '$root/clients'), hasLength(2));
  });

  for (final name in [...backupCollections, ...backupBookCollections]) {
    test('$name en échec : pas de sauvegarde', () async {
      await fill();
      final error = FirebaseException(
        plugin: 'cloud_firestore',
        code: 'unavailable',
      );
      db.onPage = (page) {
        if (page.path.endsWith('/$name')) throw error;
      };
      await expectLater(
        backups.read('w1', _director, photos: false),
        throwsA(same(error)),
      );
    });
  }

  test('la deuxième page en échec : pas de sauvegarde', () async {
    for (var i = 0; i < 501; i++) {
      await put('clients/c${'$i'.padLeft(3, '0')}');
    }
    var pages = 0;
    db.onPage = (page) {
      if (page.path == '$root/clients' && ++pages == 2) throw StateError('x');
    };
    await expectLater(
      backups.read('w1', _director, photos: false),
      throwsStateError,
    );
  });

  test('le compte en échec : pas de sauvegarde', () async {
    db.onCount = (_) => throw StateError('x');
    await expectLater(
      backups.read('w1', _director, photos: false),
      throwsStateError,
    );
  });

  group('données changées pendant la copie : pas de sauvegarde,', () {
    Future<void> check(String during, Future<void> Function() change) async {
      await fill();
      var done = false;
      db.onPage = (page) async {
        if (done || page.path != '$root/$during') return;
        done = true;
        await change();
      };
      await expectLater(
        backups.read('w1', _director, photos: false),
        refused(contains('ont changé pendant la copie')),
      );
      expect(done, isTrue);
    }

    test(
      'opération ajoutée avant la lecture de son livre',
      () => check(
        'books/b1/operations',
        () => put('books/b1/operations/o2', {'amountCents': 1}),
      ),
    );
    test(
      'opération ajoutée après la lecture de son livre',
      () => check(
        'books/b2/operations',
        () => put('books/b1/operations/o2', {'amountCents': 1}),
      ),
    );
    test(
      'modification, vue par le journal',
      () => check('books/b2/operations', () => put('audit/a1')),
    );
    test(
      'client supprimé',
      () => check(
        'books/b1/operations',
        () => base.doc('$root/clients/c1').delete(),
      ),
    );
    test('livre ajouté après la liste des livres', () async {
      await fill();
      // La liste est lue, les comptes commencent.
      db.onCount = (_) => put('books/b3', {'name': 'Neuf'});
      await expectLater(
        backups.read('w1', _director, photos: false),
        refused(contains('ont changé pendant la copie')),
      );
    });
  });

  test('saisie encore en attente : pas de sauvegarde', () async {
    await fill();
    db.pending.add('$root/books/b1/operations');
    await expectLater(
      backups.read('w1', _director, photos: false),
      refused(contains('attendent encore')),
    );
  });

  test('un arrêt demandé pendant la lecture ne lit plus rien', () async {
    await fill();
    await expectLater(
      backups.read(
        'w1',
        _director,
        photos: false,
        onProgress: (_, _) => throw StateError('arrêt'),
      ),
      throwsStateError,
    );
    final read = db.pages.length;
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(db.pages, hasLength(read));
  });

  test('réservée au Directeur en fonction, sans rien lire', () async {
    for (final by in [
      _member(Role.chargeFinances),
      _member(Role.caissier),
      _member(Role.caissierInterim),
      _member(Role.directeur, status: MemberStatus.revoked),
    ]) {
      await expectLater(
        backups.read('w1', by, photos: false),
        refused('Seul le Directeur peut faire une sauvegarde.'),
      );
    }
    expect(db.pages, isEmpty);
    expect(db.counts, isEmpty);
  });

  test("l'estimation couvre les documents, sans les lire", () async {
    await fill();
    for (var i = 0; i < 1500; i++) {
      await put('books/b1/operations/x$i');
    }
    final without = await backups.estimateReads('w1', photos: false);
    // Seule la liste des livres est lue.
    expect(db.pages.map((p) => p.path), everyElement('$root/books'));
    expect(without, greaterThanOrEqualTo(1505));
    expect(without, lessThan(1505 + 150));
    expect(
      await backups.estimateReads('w1', photos: true),
      greaterThan(without),
    );
  });
}
