import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/domain/backup.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/operation.dart';
import 'package:livre_de_caisse/domain/restore.dart';
import 'package:livre_de_caisse/domain/role.dart';

import '../helpers/restore_fixtures.dart';

const _by = Member(
  uid: 'dir',
  displayName: 'Awa Essai',
  email: 'awa@example.org',
  role: Role.directeur,
);
final _at = DateTime.utc(2026, 12, 25, 8);

Operation _restored(Operation old) =>
    restoredOperation(old, bookId: 'neuf', by: _by, at: _at);

void main() {
  group('restoredOperation', () {
    test('ligne simple de celui qui restaure, liens et photo retirés', () {
      final old = Operation.fromMap(
        'b1',
        'o1',
        savedOp(
          note: 'Pour le studio',
          over: {
            'transferId': 't1',
            'paymentId': 'p1',
            'hasAttachment': true,
            'rev': 4,
            'updatedAt': 1700000000000,
            'lastAuditId': 'a1',
            'createdAsInterim': true,
          },
        ),
      );
      final op = _restored(old);
      expect(op.toMap(), {
        ...old.toMap(),
        'note': "Pour le studio Saisi à l'origine par Bo Fictif.",
        'createdByUid': 'dir',
        'createdByName': 'Awa Essai',
        'createdAt': _at.millisecondsSinceEpoch,
        'createdAsInterim': false,
        'updatedAt': null,
        'lastAuditId': null,
        'hasAttachment': false,
        'rev': 1,
        'transferId': null,
        'paymentId': null,
      });
      expect(op.id, 'rs_o1');
      expect(op.bookId, 'neuf');
    });

    test('un change garde ses deux montants', () {
      final op = _restored(
        Operation.fromMap('b1', 'o1', savedOp(kind: 'exchange', cents: 1000)),
      );
      expect(op.effectCents(Currency.usd), -1000);
      expect(op.effectCents(Currency.cdf), 2800000);
    });

    test('note : 500 signes au plus, auteur toujours entier', () {
      for (final note in ['', 'x' * 500, '${'x' * 451}😀${'y' * 40}']) {
        for (final name in ['Bo', 'N' * 100]) {
          final text = _restored(
            Operation.fromMap(
              'b1',
              'o1',
              savedOp(note: note, over: {'createdByName': name}),
            ),
          ).note;
          expect(text.length, lessThanOrEqualTo(500));
          expect(text, endsWith("Saisi à l'origine par $name."));
        }
      }
    });

    test("restaurée deux fois : l'auteur reste celui d'origine", () {
      final once = _restored(Operation.fromMap('b1', 'o1', savedOp()));
      final twice = _restored(once);
      expect(twice.note, once.note);
      expect(twice.id, 'rs_rs_o1');
    });

    test('identifiant : 128 signes au plus, jamais confondu', () {
      expect(restoredOperationId('a' * 125), 'rs_${'a' * 125}');
      final x = restoredOperationId('${'a' * 200}x');
      final y = restoredOperationId('${'a' * 200}y');
      expect(x, isNot(y));
      for (final id in [x, y]) {
        expect(id, matches(r'^rs_[A-Za-z0-9_-]{1,125}$'));
      }
      expect(restoredOperationId('${'a' * 200}x'), x);
    });
  });

  test('nom du livre : 60 signes au plus', () {
    expect(restoredBookName('Caisse'), 'Caisse (restauré)');
    final long = restoredBookName('L' * 60);
    expect(long, hasLength(60));
    expect(long, endsWith('L (restauré)'));
  });

  group('bookRestores', () {
    test('par livre : actives dans l\'ordre, supprimées comptées', () {
      final (:books, :unreadable) = bookRestores(
        savedCopy(
          operations: {
            'b1/c': savedOp(day: 2, createdAt: 10),
            'b1/b': savedOp(createdAt: 20),
            'b1/a': savedOp(createdAt: 30),
            'b1/z': savedOp(over: {'status': 'deleted'}),
            'b2/x': savedOp(),
          },
          books: {
            'b2': savedBook(name: 'banque'),
            'b1': savedBook(),
          },
        ),
      );
      expect(unreadable, 0);
      expect([for (final r in books) r.saved.id], ['b2', 'b1']);
      expect([for (final op in books[1].operations) op.id], ['b', 'a', 'c']);
      expect(books[1].deleted, 1);
      expect(books[1].problem, isNull);
      expect(books[1].ids, {'rs_a', 'rs_b', 'rs_c'});
    });

    test('opérations absentes ou illisibles : dit, pas « aucune »', () {
      BookRestore first(Backup b) => bookRestores(b).books.single;
      expect(
        first(
          Backup(
            at: DateTime.utc(2026),
            byName: 'Awa',
            withPhotos: false,
            collections: {
              'books': [(path: 'books/b1', data: savedBook())],
            },
          ),
        ).problem,
        contains('ne contient pas les opérations'),
      );
      expect(
        first(
          savedCopy(
            operations: {
              'b1/a': savedOp(),
              'b1/b': savedOp(over: {'kind': 'futur'}),
            },
          ),
        ).problem,
        contains('(1) sont illisibles'),
      );
      final bad = bookRestores(savedCopy(books: {'b1': {}}));
      expect(bad.books, isEmpty);
      expect(bad.unreadable, 1);
    });
  });
}
