import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:livre_de_caisse/data/cash_services.dart';
import 'package:livre_de_caisse/data/pending_writes.dart';
import 'package:livre_de_caisse/domain/book.dart';
import 'package:livre_de_caisse/domain/categories.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/operation.dart';
import 'package:livre_de_caisse/domain/role.dart';

import '../helpers/gated_firestore.dart';

const _ws = 'w1';
const _dir = Member(
  uid: 'dir',
  displayName: 'Awa',
  email: 'dir@radio.cd',
  role: Role.directeur,
);

void main() {
  group('PendingWrites', () {
    test('compte à la hausse puis à la baisse, erreur comprise', () async {
      final p = PendingWrites();
      final seen = <int>[];
      final sub = p.count.listen(seen.add);
      await pumpEventQueue();

      final a = Completer<int>(), b = Completer<void>();
      final fa = p.track(a.future), fb = p.track(b.future);
      expect(p.current, 2);
      a.complete(7);
      expect(await fa, 7);
      expect(p.current, 1);
      b.completeError(StateError('refus'));
      await expectLater(fb, throwsStateError);
      expect(p.current, 0);

      await pumpEventQueue();
      expect(seen, [0, 1, 2, 1, 0]);
      await sub.cancel();
    });

    test('un abonné tardif reçoit le nombre actuel', () async {
      final p = PendingWrites();
      unawaited(p.track(Completer<void>().future));
      expect(await p.count.first, 1);
      expect(await p.count.first, 1);
    });

    test('mayRemain', () async {
      const short = Duration(milliseconds: 20);
      Future<void> never() => Completer<void>().future;

      final p = PendingWrites();
      expect(await p.mayRemain(() async {}), isFalse);
      // Écritures d'avant un redémarrage : inconnues du compteur.
      expect(await p.mayRemain(never, timeout: short), isTrue);
      expect(await p.mayRemain(() async => throw StateError('x')), isTrue);
      // Saisie lancée pendant l'attente.
      expect(
        await p.mayRemain(() async {
          unawaited(p.track(never()));
        }),
        isTrue,
      );
      expect(await p.mayRemain(() async {}), isTrue);
    });
  });

  group('chaque écriture de la caisse est comptée', () {
    late GatedFirestore db;
    late CashServices cash;
    late String bookId;
    late Operation op;

    Future<String> record() => cash.operations.record(
      _ws,
      _dir,
      bookId: bookId,
      bookName: 'Caisse',
      kind: OpKind.entree,
      title: 'Don',
      currency: Currency.usd,
      amountCents: 50000,
      rateX100: 280000,
      date: DateTime(2026, 12, 21),
      categoryId: categories.first.id,
    );

    setUp(() async {
      db = GatedFirestore();
      cash = CashServices.fromFirestore(db);
      await db
          .doc('workspaces/$_ws/members/cai')
          .set(
            const Member(
              uid: 'cai',
              displayName: 'Bob',
              email: 'cai@radio.cd',
              role: Role.caissier,
            ).toMap(),
          );
      bookId = await cash.books.createBook(
        _ws,
        _dir,
        name: 'Caisse',
        type: BookType.caisseBanque,
        color: 0xFF1565C0,
      );
      await record();
      op = (await cash.operations.watchMonth(_ws, bookId, 2026, 12).first)
          .single;
    });

    final writes = <String, Future<void> Function()>{
      'livre créé': () => cash.books.createBook(
        _ws,
        _dir,
        name: 'Projets',
        type: BookType.caisseBanque,
        color: 0xFF1565C0,
      ),
      'livre archivé': () =>
          cash.books.updateBook(_ws, _dir, bookId, archived: true),
      'accès changé': () =>
          cash.books.setAccess(_ws, _dir, 'cai', [bookId], previous: const []),
      'taux fixé': () => cash.rates.setRate(_ws, _dir, 280000),
      'opération enregistrée': () => record(),
      'opération modifiée': () => cash.operations.edit(
        _ws,
        _dir,
        before: op,
        after: Operation.fromMap(bookId, op.id, {
          ...op.toMap(),
          'title': 'Don reçu',
        }),
      ),
      'opération supprimée': () => cash.operations.delete(_ws, _dir, op),
    };
    for (final MapEntry(key: name, value: write) in writes.entries) {
      test(name, () async {
        expect(cash.pendingWrites.current, 0);
        final ok = db.gate = Completer<void>();
        final first = write();
        expect(cash.pendingWrites.current, 1); // dès le lancement
        await pumpEventQueue();
        expect(cash.pendingWrites.current, 1);

        final refused = db.gate = Completer<void>();
        // La première attend toujours sa propre réponse.
        final second = write();
        final failure = expectLater(second, throwsA(isA<FirebaseException>()));
        expect(cash.pendingWrites.current, 2);
        await pumpEventQueue();
        refused.completeError(
          FirebaseException(plugin: 'firestore', code: 'permission-denied'),
        );
        await failure;
        expect(cash.pendingWrites.current, 1);

        ok.complete();
        await first;
        expect(cash.pendingWrites.current, 0);
      });
    }
  });
}
