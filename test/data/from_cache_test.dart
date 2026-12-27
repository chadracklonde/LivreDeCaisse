import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:livre_de_caisse/data/audit_log.dart';
import 'package:livre_de_caisse/data/book_repository.dart';
import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/data/operation_repository.dart';
import 'package:livre_de_caisse/data/rate_repository.dart';
import 'package:livre_de_caisse/domain/book.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/role.dart';

import '../helpers/scripted_firestore.dart';

const _books = 'workspaces/w1/books';

Member _m(Role role, [List<String> bookIds = const []]) => Member(
  uid: 'u',
  displayName: 'Nom',
  email: 'u@radio.cd',
  role: role,
  bookIds: bookIds,
);

Map<String, dynamic> _book(String name) => Book(
  id: '',
  name: name,
  type: BookType.caisseBanque,
  color: 1,
  archived: false,
  openingUsdCents: 0,
  openingCdfCents: 0,
  balanceUsdCents: 0,
  balanceCdfCents: 0,
  createdAt: DateTime.utc(2026),
).toCreateMap(lastAuditId: 'a');

void main() {
  late ScriptedFirestore db;
  setUp(() => db = ScriptedFirestore());

  /// Reçoit tout ; chaque résultat est résumé par [show].
  Future<List<String>> Function() listen<T>(
    Stream<Loaded<T>> stream,
    String Function(T) show,
  ) {
    final got = <String>[];
    final sub = stream.listen(
      (l) => got.add(
        '${show(l.value)}${l.fromCache ? ' cache' : ''}'
        '${l.incomplete ? ' incomplet' : ''}'
        '${l.skipped > 0 ? ' ignoré${l.skipped}' : ''}',
      ),
    );
    addTearDown(sub.cancel);
    return () async {
      await pumpEventQueue();
      final out = [...got];
      got.clear();
      return out;
    };
  }

  String names(List<Book> l) => '[${l.map((b) => b.name).join(',')}]';

  test('opérations et taux : cache vide, puis serveur vide', () async {
    final audit = AuditLog(db);
    final month = listen(
      OperationRepository(db, audit).watchMonthLoaded('w1', 'b1', 2026, 12),
      (l) => '${l.length}',
    );
    final rate = listen(
      RateRepository(db, audit).watchCurrentLoaded('w1'),
      (r) => '${r?.rateX100}',
    );
    for (final cache in [true, false]) {
      db.emitQuery('$_books/b1/operations', {}, cache: cache);
      db.emitQuery('workspaces/w1/rates', {}, cache: cache);
    }
    expect(await month(), ['0 cache', '0']);
    expect(await rate(), ['null cache', 'null']);
  });

  test(
    'opérations : un envoi en cours est dit, sans passer pour le cache',
    () async {
      final seen = <(bool, bool)>[];
      final sub = OperationRepository(db, AuditLog(db))
          .watchMonthLoaded('w1', 'b1', 2026, 12)
          .listen((l) => seen.add((l.fromCache, l.pending)));
      addTearDown(sub.cancel);
      db
        ..emitQuery('$_books/b1/operations', {}, pending: true)
        ..emitQuery('$_books/b1/operations', {});
      await pumpEventQueue();
      expect(seen, [(false, true), (false, false)]);
    },
  );

  test('livres du Directeur : provenance de la liste', () async {
    final seen = listen(
      BookRepository(
        db,
        AuditLog(db),
      ).watchBooksLoaded('w1', _m(Role.directeur)),
      names,
    );
    db.emitQuery(_books, {}, cache: true);
    db.emitQuery(_books, {'b1': _book('Un')});
    expect(await seen(), ['[] cache', '[Un]']);
  });

  test('livres des autres : un absent du cache est inconnu', () async {
    final seen = listen(
      BookRepository(
        db,
        AuditLog(db),
      ).watchBooksLoaded('w1', _m(Role.caissier, ['b1', 'b2', 'b3'])),
      names,
    );
    db.emitDoc('$_books/b1', _book('Un'), cache: true);
    db.emitDoc('$_books/b2', null, cache: true);
    expect(await seen(), isEmpty); // b3 n'a pas répondu
    db.emitDocError(
      '$_books/b3',
      FirebaseException(plugin: 'firestore', code: 'permission-denied'),
    );
    expect(await seen(), ['[Un] cache incomplet']);
    db.emitDoc('$_books/b2', null); // le serveur : il n'existe pas
    expect(await seen(), ['[Un] cache']);
    db.emitDoc('$_books/b1', _book('Un'));
    expect(await seen(), ['[Un]']);
  });

  test(
    'livres des autres : un livre illisible compte comme vu, signalé ignoré',
    () async {
      final seen = listen(
        BookRepository(
          db,
          AuditLog(db),
        ).watchBooksLoaded('w1', _m(Role.caissier, ['b1', 'b2', 'b3'])),
        names,
      );
      db.emitDoc('$_books/b1', _book('Un'), cache: true);
      db.emitDoc('$_books/b2', {..._book('Deux'), 'type': 'zzz'}, cache: true);
      expect(await seen(), isEmpty); // b3 n'a pas répondu
      db.emitDoc('$_books/b3', _book('Trois'), cache: true);
      expect(await seen(), ['[Trois,Un] cache ignoré1']);
      db.emitDoc('$_books/b1', _book('Un'));
      db.emitDoc('$_books/b2', {..._book('Deux'), 'type': 'zzz'});
      db.emitDoc('$_books/b3', _book('Trois'));
      expect((await seen()).last, '[Trois,Un] ignoré1');
    },
  );

  test('livres des autres : celui dont la lecture échoue est nommé, les '
      'autres restent ; un illisible n’est pas en échec', () async {
    final seen = <(String, Set<String>, int)>[];
    final sub = BookRepository(db, AuditLog(db))
        .watchBooksLoaded('w1', _m(Role.caissier, ['b1', 'b2', 'b3']))
        .listen((l) => seen.add((names(l.value), l.failed, l.skipped)));
    addTearDown(sub.cancel);
    db
      ..emitDoc('$_books/b1', _book('Un'))
      ..emitDoc('$_books/b2', {'name': 'abîmé'})
      ..emitDoc('$_books/b3', _book('Trois'));
    await pumpEventQueue();
    expect(seen.last.$2, isEmpty);
    db.emitDocError(
      '$_books/b3',
      FirebaseException(plugin: 'firestore', code: 'unavailable'),
    );
    await pumpEventQueue();
    expect((seen.last.$1, seen.last.$3), ('[Un]', 1));
    expect(seen.last.$2, {'b3'});
  });

  test('membre sans livre : réponse sûre, sans lecture', () async {
    final seen = listen(
      BookRepository(
        db,
        AuditLog(db),
      ).watchBooksLoaded('w1', _m(Role.caissier)),
      names,
    );
    expect(await seen(), ['[]']);
  });

  for (final role in [Role.directeur, Role.chargeFinances]) {
    test('livres (${role.name}) : un solde en cours d’envoi est dit', () async {
      final seen = <(bool, bool)>[];
      final sub = BookRepository(db, AuditLog(db))
          .watchBooksLoaded('w1', _m(role, ['b1']))
          .listen((l) => seen.add((l.fromCache, l.pending)));
      addTearDown(sub.cancel);
      for (final pending in [true, false]) {
        role == Role.directeur
            ? db.emitQuery(_books, {'b1': _book('A')}, pending: pending)
            : db.emitDoc('$_books/b1', _book('A'), pending: pending);
      }
      await pumpEventQueue();
      expect(seen, [(false, true), (false, false)]);
    });
  }
}
