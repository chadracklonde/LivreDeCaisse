import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:livre_de_caisse/data/audit_log.dart';
import 'package:livre_de_caisse/data/book_repository.dart';
import 'package:livre_de_caisse/data/team_repository.dart';
import 'package:livre_de_caisse/domain/book.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/role.dart';

const _ws = 'w1';

Member _m(String uid, Role role, {List<String> bookIds = const []}) => Member(
  uid: uid,
  displayName: 'Nom $uid',
  email: '$uid@radio.cd',
  role: role,
  bookIds: bookIds,
);

void main() {
  late FakeFirebaseFirestore db;
  late BookRepository repo;
  final dir = _m('dir', Role.directeur);

  Future<Map<String, dynamic>> rawBook(String id) async =>
      (await db.doc('workspaces/$_ws/books/$id').get()).data()!;

  Future<List<Map<String, dynamic>>> audits() async =>
      (await db.collection('workspaces/$_ws/audit').get()).docs
          .map((d) => {'id': d.id, ...d.data()})
          .toList();

  setUp(() async {
    db = FakeFirebaseFirestore();
    repo = BookRepository(db, AuditLog(db));
    await db
        .doc('workspaces/$_ws/members/cai')
        .set(_m('cai', Role.caissier, bookIds: ['b1']).toMap());
    await db.doc('workspaces/$_ws/members/dir').set(dir.toMap());
  });

  test('createBook écrit le livre et l\'audit bookCreated', () async {
    final id = await repo.createBook(
      _ws,
      dir,
      name: 'Caisse principale',
      type: BookType.caisseBanque,
      color: 0xFF336699,
      openingUsdCents: 1000,
      openingCdfCents: 250000,
    );
    final b = await rawBook(id);
    expect(b['name'], 'Caisse principale');
    expect(b['type'], 'caisseBanque');
    expect(b['archived'], false);
    expect(b['balanceUsdCents'], 1000);
    expect(b['balanceCdfCents'], 250000);
    expect(b['openingUsdCents'], 1000);
    expect(b.containsKey('lastOpId'), false);
    expect(b['createdAt'], isA<int>());
    final a = await audits();
    expect(a.length, 1);
    expect(a.single['id'], b['lastAuditId']);
    expect(a.single['action'], 'bookCreated');
    expect(a.single['targetId'], id);
    expect(a.single['bookId'], id);
    expect(a.single['uid'], 'dir');
  });

  test('createBook : onSent donne l\'id sans attendre le serveur', () async {
    String? sent;
    final done = repo.createBook(
      _ws,
      dir,
      name: 'Caisse',
      type: BookType.caisseBanque,
      color: 1,
      onSent: (id) => sent = id,
    );
    expect(sent, isNotNull);
    expect(await done, sent);
  });

  Future<String> make(String name) => repo.createBook(
    _ws,
    dir,
    name: name,
    type: BookType.caisseEspeces,
    color: 1,
  );

  test('watchBooks : le Directeur voit tout, triés par nom', () async {
    await make('Zèbre');
    await make('Alpha');
    final books = await repo.watchBooks(_ws, dir).first;
    expect(books.map((b) => b.name), ['Alpha', 'Zèbre']);
  });

  test(
    'watchBooks : un caissier ne voit que sa liste, absent ignoré',
    () async {
      final id1 = await make('Un');
      await make('Deux');
      final me = _m('cai', Role.caissier, bookIds: [id1, 'fantome']);
      final books = await repo.watchBooks(_ws, me).first;
      expect(books.map((b) => b.id), [id1]);
    },
  );

  test('watchBooks : liste vide donne une liste vide', () async {
    final books = await repo.watchBooks(_ws, _m('cai', Role.caissier)).first;
    expect(books, isEmpty);
  });

  test(
    'watchBooks : un livre ajouté plus tard apparaît dans le flux',
    () async {
      final id1 = await make('Un');
      final me = _m('cai', Role.caissier, bookIds: [id1, 'later']);
      final emitted = <List<String>>[];
      final sub = repo
          .watchBooks(_ws, me)
          .listen((l) => emitted.add([for (final b in l) b.id]));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await db
          .doc('workspaces/$_ws/books/later')
          .set(
            Book(
              id: 'later',
              name: 'Tard',
              type: BookType.caisseEspeces,
              color: 1,
              archived: false,
              openingUsdCents: 0,
              openingCdfCents: 0,
              balanceUsdCents: 0,
              balanceCdfCents: 0,
              createdAt: DateTime.utc(2026),
            ).toCreateMap(lastAuditId: 'a'),
          );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await sub.cancel();
      expect(emitted.last.toSet(), {id1, 'later'});
    },
  );

  test(
    'updateBook n\'écrit que les champs donnés et change lastAuditId',
    () async {
      final id = await make('Un');
      final before = await rawBook(id);
      await repo.updateBook(_ws, dir, id, archived: true);
      final after = await rawBook(id);
      expect(after['archived'], true);
      expect(after['name'], 'Un');
      expect(after['color'], 1);
      expect(after['lastAuditId'], isNot(before['lastAuditId']));
      final a = await audits();
      expect(a.length, 2);
      final last = a.firstWhere((e) => e['id'] == after['lastAuditId']);
      expect(last['action'], 'bookUpdated');
      expect(last['targetId'], id);
      expect(last['bookId'], id);
    },
  );

  test('updateBook renomme sans toucher aux soldes', () async {
    final id = await repo.createBook(
      _ws,
      dir,
      name: 'Un',
      type: BookType.caisseBanque,
      color: 1,
      openingUsdCents: 500,
    );
    await repo.updateBook(_ws, dir, id, name: 'Neuf', color: 7);
    final b = await rawBook(id);
    expect(b['name'], 'Neuf');
    expect(b['color'], 7);
    expect(b['archived'], false);
    expect(b['balanceUsdCents'], 500);
  });

  test('setAccess met à jour bookIds et trace bookAccessChanged', () async {
    await repo.setAccess(_ws, dir, 'cai', ['b1', 'b2'], previous: ['b1']);
    final m = (await db.doc('workspaces/$_ws/members/cai').get()).data()!;
    expect(m['bookIds'], ['b1', 'b2']);
    expect(m['role'], 'caissier');
    final a = await audits();
    expect(a.single['action'], 'bookAccessChanged');
    expect(a.single['targetId'], 'cai');
    expect(a.single['bookId'], isNull);
    expect((a.single['detail'] as String).length, lessThanOrEqualTo(300));
  });

  test('setAccess : détail en nombres de livres, sans identifiant', () async {
    for (final (before, after, detail) in [
      (['a', 'b'], ['a', 'c', 'd'], 'Accès : +2 livres, −1 livre (3 au total)'),
      (<String>[], ['a'], 'Accès : +1 livre (1 au total)'),
      (['a', 'b', 'c'], ['a'], 'Accès : −2 livres (1 au total)'),
      (['a'], ['a'], 'Accès : inchangé (1 au total)'),
      (['a'], <String>[], 'Accès retiré : aucun livre'),
    ]) {
      await repo.setAccess(_ws, dir, 'cai', after, previous: before);
      final m = (await db.doc('workspaces/$_ws/members/cai').get()).data()!;
      expect(m['bookIds'], after);
      expect((await audits()).map((a) => a['detail']), contains(detail));
    }
  });

  test('setAccess refuse le Directeur', () async {
    expect(
      () => repo.setAccess(_ws, dir, 'dir', ['b1'], previous: const []),
      throwsA(isA<CannotModifyDirector>()),
    );
    expect(await audits(), isEmpty);
  });

  test(
    'watchBooks ignore un livre illisible (Directeur), ordre conservé',
    () async {
      final a = await make('Alpha');
      final b = await make('Bravo');
      final c = await make('Charlie');
      await db.doc('workspaces/$_ws/books/$b').update({'type': 'zzz'});
      final books = await repo.watchBooks(_ws, dir).first;
      expect(books.map((x) => x.id), [a, c]);
      final l = await repo.watchBooksLoaded(_ws, dir).first;
      expect(l.value.map((x) => x.id), [a, c]);
      expect(l.skipped, 1);
    },
  );

  test(
    'watchBooks : un livre illisible ne bloque pas les autres (membre)',
    () async {
      final a = await make('Alpha');
      final b = await make('Bravo');
      final c = await make('Charlie');
      await db.doc('workspaces/$_ws/books/$b').update({
        'balanceUsdCents': null,
      });
      final me = _m('cai', Role.caissier, bookIds: [a, b, c]);
      final l = await repo.watchBooksLoaded(_ws, me).first;
      expect(l.value.map((x) => x.id), [a, c]);
      expect(l.fromCache, false);
      expect(l.incomplete, false);
      expect(l.skipped, 1);
    },
  );
}
