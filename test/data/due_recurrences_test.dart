import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/data/due_recurrences.dart';
import 'package:livre_de_caisse/domain/recurrence.dart';
import 'package:livre_de_caisse/domain/role.dart';

import '../helpers/gated_firestore.dart';
import '../helpers/planning_screens.dart';
import '../helpers/receipt_screens.dart';

Future<void> _settle() => Future<void>.delayed(const Duration(milliseconds: 5));

void main() {
  late GatedFirestore db;
  late PlanningWorld world;
  late DueRecurrences due;
  final today = dayMs(2026, 12, 22);

  setUp(() async {
    db = GatedFirestore();
    world = PlanningWorld(db);
    for (final id in ['b1', 'b2']) {
      await world.putBook(book(id, 'Livre $id'));
    }
    await world.putBook(book('b3', 'Ancien', archived: true));
    await world.putRecurrence(recurrence());
    await world.putRecurrence(recurrence(id: 'r2', active: false));
    await world.putRecurrence(recurrence(bookId: 'b2', nextIndex: 2));
    await world.putRecurrence(recurrence(bookId: 'b3'));
    due = DueRecurrences(
      books: world.books,
      recurrences: world.recurrences,
      workspaceId: ws,
      me: member(Role.chargeFinances, books: const ['b1', 'b2', 'b3']),
    );
    addTearDown(due.dispose);
  });

  test('avant toute réponse : rien, sans dire « aucune »', () {
    expect(due.at(today), (
      count: 0,
      more: false,
      sure: false,
      answered: false,
    ));
  });

  test('additionne les livres ouverts, sans les suspendues', () async {
    due.start();
    await _settle();
    expect(due.at(today), (count: 4, more: false, sure: true, answered: true));
    expect(due.at(dayMs(2026, 12, 30)).count, 6);
  });

  test('suit les changements', () async {
    due.start();
    await _settle();
    var changes = 0;
    due.addListener(() => changes++);
    await world.putRecurrence(recurrence(nextIndex: 1, rev: 2));
    await _settle();
    expect(due.at(today).count, 3);
    expect(changes, greaterThan(0));
  });

  test('24 ou plus dans une récurrence : au moins', () async {
    await world.putRecurrence(
      recurrence(frequency: Frequency.weekly, startMs: dayMs(2025, 1, 1)),
    );
    due.start();
    await _settle();
    final d = due.at(today);
    expect((d.count, d.more), (25, true));
  });

  test('cache ou illisible : pas sûr', () async {
    world.recurrences.cut.offline = true;
    due.start();
    await _settle();
    expect(due.at(today), (count: 4, more: false, sure: false, answered: true));
  });

  test('lecture coupée : ses échéances disparaissent, jusqu’à la '
      'reprise', () async {
    due.start();
    await _settle();
    world.recurrences.cut.fail();
    await _settle();
    expect(due.at(today), (count: 0, more: false, sure: false, answered: true));
    due.retry();
    await _settle();
    expect(due.at(today), (count: 4, more: false, sure: true, answered: true));
  });

  test('livre retiré ou archivé : ses échéances disparaissent', () async {
    due.start();
    await _settle();
    await world.putBook(book('b1', 'Livre b1', archived: true));
    await _settle();
    expect(due.at(today).count, 1);
  });

  test('par livre, dans l’ordre des noms ; un échec ne touche que le '
      'sien', () async {
    await world.putBook(book('b1', 'Zone'));
    expect(due.byBook(today), isEmpty);
    due.start();
    await _settle();
    expect(
      [
        for (final d in due.byBook(today))
          (d.book.name, d.due.count, d.due.sure),
      ],
      [('Livre b2', 1, true), ('Zone', 3, true)],
    );
    world.recurrences.cut.fail();
    await _settle();
    expect(
      [for (final d in due.byBook(today)) (d.due.count, d.due.sure, d.failed)],
      [(0, false, true), (0, false, true)],
    );
    expect(world.recurrences.asked, ['b2', 'b1']);
  });

  test('un livre en échec : dit, l’autre reste sûr ; repris', () async {
    due.start();
    await _settle();
    world.bookReads.refuse('$root/books/b1');
    await _settle();
    expect(due.booksFailed, isTrue);
    expect(
      [for (final d in due.byBook(today)) (d.book.id, d.due.sure)],
      [('b2', true)],
    );
    // Le total de la pastille, lui, est incomplet.
    expect(due.at(today).sure, isFalse);
    world.bookReads.allow('$root/books/b1');
    due.retry();
    await _settle();
    expect(due.booksFailed, isFalse);
    expect(due.at(today), (count: 4, more: false, sure: true, answered: true));
  });

  test('livre ou récurrence illisible : chaque livre reste sûr, pas le '
      'total', () async {
    await db.doc('$root/books/b3').set({'name': 'abîmé'});
    await db.doc('$root/books/b1/recurrences/x').set({'title': 'abîmée'});
    due.start();
    await _settle();
    expect(
      [for (final d in due.byBook(today)) (d.due.sure, d.unreadable)],
      [(true, true), (true, false)],
    );
    expect(due.at(today).sure, isFalse);
    expect(due.booksFailed, isFalse);
  });

  test('livres coupés : pas sûr, repris ensuite', () async {
    due.start();
    await _settle();
    world.books.cut.fail();
    await _settle();
    expect(due.at(today).sure, isFalse);
    due.retry();
    await _settle();
    expect(due.at(today).sure, isTrue);
  });

  test('fermée : plus aucune lecture', () async {
    final other = DueRecurrences(
      books: world.books,
      recurrences: world.recurrences,
      workspaceId: ws,
      me: member(Role.directeur),
    )..start();
    await _settle();
    other.dispose();
    await db.doc('$root/books/b1/recurrences/r1').delete();
    await _settle();
    // Un écouteur prévenu après la fermeture lèverait une erreur ici.
    expect(other.at(today).answered, isFalse);
  });
}
