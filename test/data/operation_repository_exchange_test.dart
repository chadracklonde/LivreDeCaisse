import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:livre_de_caisse/data/cash_services.dart';
import 'package:livre_de_caisse/data/operation_repository.dart';
import 'package:livre_de_caisse/data/outbox.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/operation.dart';
import 'package:livre_de_caisse/domain/role.dart';

import '../helpers/checked_operations.dart';
import '../helpers/gated_firestore.dart';

const _ws = 'w1';
const _book = 'workspaces/$_ws/books/b1';

Member _m(
  String uid,
  Role role, {
  MemberStatus status = MemberStatus.active,
  DateTime? from,
  DateTime? until,
  List<String> books = const ['b1'],
}) => Member(
  uid: uid,
  displayName: 'Nom $uid',
  email: '$uid@radio.cd',
  role: role,
  status: status,
  interimFrom: from,
  interimUntil: until,
  bookIds: books,
);

Matcher get _refused => throwsA(
  isA<OperationException>().having((e) => e.messageFr, 'messageFr', isNotEmpty),
);

String _plain(String s) =>
    s.replaceAll('\u00a0', ' ').replaceAll('\u202f', ' ');

void main() {
  late SharedPreferences prefs;
  late GatedFirestore db;
  late Outbox box;
  late CashServices cash;
  late CheckedOperations repo;
  final dir = _m('dir', Role.directeur, books: const []);
  final fin = _m('fin', Role.chargeFinances);
  final cai = _m('cai', Role.caissier);

  Future<Map<String, dynamic>> doc(String path) async =>
      (await db.doc(path).get()).data()!;
  Future<List<int>> balances() async {
    final b = await doc(_book);
    return [b['balanceUsdCents'] as int, b['balanceCdfCents'] as int];
  }

  Future<int> count(String path) async =>
      (await db.collection(path).get()).docs.length;

  Future<String> exchange({
    Member? by,
    Currency from = Currency.usd,
    int fromAmountCents = 1000,
    Currency to = Currency.cdf,
    int toAmountCents = 2800000,
    int rateX100 = 280000,
    DateTime? date,
    String note = '',
    String bookId = 'b1',
    String? bookName,
  }) => repo.recordExchange(
    _ws,
    by ?? cai,
    bookId: bookId,
    from: from,
    fromAmountCents: fromAmountCents,
    to: to,
    toAmountCents: toAmountCents,
    rateX100: rateX100,
    date: date ?? DateTime(2026, 12, 21, 15, 30),
    note: note,
    bookName: bookName,
  );

  Future<void> expectUntouched(Future<void> Function() action) async {
    final book = await doc(_book);
    await expectLater(action(), _refused);
    expect(await doc(_book), book);
    expect(await count('$_book/operations'), 0);
    expect(box.pending, isEmpty);
    expect(box.refused, isEmpty);
    expect(cash.pendingWrites.current, 0);
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    db = GatedFirestore();
    box = Outbox(prefs);
    cash = CashServices.fromFirestore(db, outbox: box);
    repo = CheckedOperations(
      db,
      cash.audit,
      pending: cash.pendingWrites,
      outbox: box,
    );
    await db.doc(_book).set({
      'name': 'Caisse',
      'type': 'caisseEspeces',
      'color': 1,
      'archived': false,
      'openingUsdCents': 1000,
      'openingCdfCents': 0,
      'balanceUsdCents': 1000,
      'balanceCdfCents': 0,
      'createdAt': 1700000000000,
      'lastAuditId': 'a0',
    });
  });

  group('recordExchange', () {
    test('10,00 \$ contre 28 000,00 FC : les deux soldes bougent', () async {
      final id = await exchange(note: ' à la banque');
      expect(await balances(), [0, 2800000]);
      final book = await doc(_book);
      expect(book['lastOpId'], id);
      final raw = await doc('$_book/operations/$id');
      expect(raw, {
        'kind': 'exchange',
        'title': 'Change USD → CDF',
        'currency': 'USD',
        'amountCents': 1000,
        'rateX100': 280000,
        'date': DateTime.utc(2026, 12, 21).millisecondsSinceEpoch,
        'categoryId': 'autre',
        'note': ' à la banque',
        'status': 'active',
        'createdByUid': 'cai',
        'createdByName': 'Nom cai',
        'createdAt': raw['createdAt'],
        'createdAsInterim': false,
        'updatedAt': null,
        'lastAuditId': null,
        'hasAttachment': false,
        'rev': 1,
        'transferId': null,
        'paymentId': null,
        'toCurrency': 'CDF',
        'toAmountCents': 2800000,
      });
      expect(raw['createdAt'], isA<int>());
      expect(await count('workspaces/$_ws/audit'), 0);
      // La pièce jointe n'existe pas pour un change.
      expect(await count('$_book/attachments'), 0);
    });

    test('CDF vers USD : titre « Change CDF → USD »', () async {
      await db.doc(_book).update({
        'balanceUsdCents': 0,
        'balanceCdfCents': 2800000,
      });
      final id = await exchange(
        from: Currency.cdf,
        fromAmountCents: 2800000,
        to: Currency.usd,
        toAmountCents: 1000,
      );
      expect(await balances(), [1000, 0]);
      final raw = await doc('$_book/operations/$id');
      expect(raw['title'], 'Change CDF → USD');
      expect((raw['currency'], raw['toCurrency']), ('CDF', 'USD'));
      expect(raw['categoryId'], 'autre');
    });

    test('la date est le jour du calendrier à minuit UTC', () async {
      final id = await exchange(date: DateTime(2026, 12, 21, 23, 59));
      expect(
        (await doc('$_book/operations/$id'))['date'],
        DateTime.utc(2026, 12, 21).millisecondsSinceEpoch,
      );
    });

    test('le Directeur, sans livre listé, et le Chargé le peuvent', () async {
      await exchange(by: dir);
      await exchange(
        by: fin,
        fromAmountCents: 1,
        toAmountCents: 1,
        rateX100: 280000,
      );
      expect(await count('$_book/operations'), 2);
    });

    test('les valeurs limites passent', () async {
      await exchange(
        fromAmountCents: maxAmountCents,
        toAmountCents: maxAmountCents,
        rateX100: maxRateX100,
      );
      expect(await balances(), [1000 - maxAmountCents, maxAmountCents]);
    });

    final refusals = <String, Future<String> Function()>{
      'mêmes devises': () => exchange(to: Currency.usd),
      'montant de départ nul': () => exchange(fromAmountCents: 0),
      'montant de départ négatif': () => exchange(fromAmountCents: -5),
      'montant d\'arrivée nul': () => exchange(toAmountCents: 0),
      'montant de départ trop grand': () =>
          exchange(fromAmountCents: maxAmountCents + 1),
      'montant d\'arrivée trop grand': () =>
          exchange(toAmountCents: maxAmountCents + 1),
      'taux absent': () => exchange(rateX100: 0),
      'taux trop élevé': () => exchange(rateX100: maxRateX100 + 1),
      'note trop longue': () => exchange(note: 'x' * 501),
      'date hors bornes': () => exchange(date: DateTime.utc(2100)),
    };
    for (final e in refusals.entries) {
      test('refus sans écriture : ${e.key}', () => expectUntouched(e.value));
    }

    test('refusé sans le droit « transferts » : révoqué', () async {
      await expectUntouched(
        () => exchange(
          by: _m('rev', Role.caissier, status: MemberStatus.revoked),
        ),
      );
    });

    test(
      'un intérimaire hors période est refusé, en période accepté',
      () async {
        final now = DateTime.now();
        final past = _m(
          'i1',
          Role.caissierInterim,
          from: now.subtract(const Duration(days: 10)),
          until: now.subtract(const Duration(days: 1)),
        );
        final future = _m(
          'i2',
          Role.caissierInterim,
          from: now.add(const Duration(days: 1)),
          until: now.add(const Duration(days: 10)),
        );
        final noPeriod = _m('i3', Role.caissierInterim);
        for (final by in [past, future, noPeriod]) {
          await expectUntouched(() => exchange(by: by));
        }
        final inPeriod = _m(
          'i4',
          Role.caissierInterim,
          from: now.subtract(const Duration(days: 1)),
          until: now.add(const Duration(days: 1)),
        );
        final id = await exchange(by: inPeriod);
        final raw = await doc('$_book/operations/$id');
        expect(raw['createdAsInterim'], isTrue);
      },
    );

    test('livre non ouvert à ce membre : refusé', () async {
      await expectUntouched(
        () => exchange(by: _m('x', Role.caissier, books: const ['b2'])),
      );
      await expectUntouched(
        () => exchange(by: _m('y', Role.chargeFinances, books: const [])),
      );
    });

    test('livre archivé ou introuvable : refusé', () async {
      await db.doc(_book).update({'archived': true});
      await expectUntouched(() => exchange(by: dir));
      await db.doc(_book).update({'archived': false});
      await db.doc('workspaces/$_ws/books/b9').set({'name': 'Autre'});
      await db.doc('workspaces/$_ws/books/b9').delete();
      await expectUntouched(() => exchange(by: dir, bookId: 'b9'));
    });

    test('deux changes lancés ensemble s\'additionnent', () async {
      await Future.wait([exchange(), exchange(fromAmountCents: 500)]);
      expect(await balances(), [-500, 5600000]);
    });
  });

  group('recordExchange et file durable', () {
    Future<Outbox> restart() async {
      await prefs.reload();
      return Outbox(prefs);
    }

    test(
      'en file avant l\'envoi, nommée avec ses deux montants, puis retirée',
      () async {
        final gate = db.gate = Completer<void>();
        final done = exchange(bookName: 'Caisse');
        await pumpEventQueue();
        expect(cash.pendingWrites.current, 1);
        final e = (await restart()).pending.single;
        expect(
          _plain(e.label),
          'Change « Change USD → CDF » de 10,00 \$ → 28 000 FC',
        );
        expect((e.bookId, e.bookName), ('b1', 'Caisse'));
        expect((e.dateLabel, e.byUid), ('21/12/2026', 'cai'));
        expect(box.refused, isEmpty);
        // Rien n'est écrit avant la réponse du serveur.
        expect(await balances(), [1000, 0]);
        gate.complete();
        expect(await done, e.opId);
        expect(box.pending, isEmpty);
        expect((await restart()).pending, isEmpty);
        expect(await balances(), [0, 2800000]);
        expect(cash.pendingWrites.current, 0);
        expect(await repo.existsOnServer(_ws, 'b1', e.opId), isTrue);
      },
    );

    test('sans nom fourni, le nom du livre est relu', () async {
      final gate = db.gate = Completer<void>();
      final done = exchange();
      await pumpEventQueue();
      expect(box.pending.single.bookName, 'Caisse');
      gate.complete();
      await done;
    });

    test('refus du serveur : passe aussitôt en refusé', () async {
      final gate = db.gate = Completer<void>();
      final failure = expectLater(
        exchange(),
        throwsA(isA<FirebaseException>()),
      );
      await pumpEventQueue();
      gate.completeError(
        FirebaseException(plugin: 'firestore', code: 'permission-denied'),
      );
      await failure;
      expect(box.pending, isEmpty);
      expect(box.refused.single.label, contains('28'));
      expect((await restart()).refused, hasLength(1));
      expect(cash.pendingWrites.current, 0);
      expect(await balances(), [1000, 0]);
    });

    test(
      'refus sans réponse claire : reste en attente, jugé plus tard',
      () async {
        final gate = db.gate = Completer<void>();
        final failure = expectLater(
          exchange(),
          throwsA(isA<OperationUnconfirmedException>()),
        );
        await pumpEventQueue();
        gate.completeError(
          FirebaseException(plugin: 'firestore', code: 'unavailable'),
        );
        await failure;
        expect(box.pending, hasLength(1));
        expect(box.refused, isEmpty);
        await box.reconcile(
          waitForPendingWrites: () async {},
          existsOnServer: (_, _) async => false,
          byUid: 'cai',
          stillSignedIn: () => true,
        );
        expect(box.refused, hasLength(1));
      },
    );

    test('confirmation perdue, renvoi refusé : déjà sur le serveur', () async {
      final gate = db.gate = Completer<void>();
      final done = exchange();
      await pumpEventQueue();
      final id = box.pending.single.opId;
      await db.doc('$_book/operations/$id').set({'x': 1});
      gate.completeError(
        FirebaseException(plugin: 'firestore', code: 'permission-denied'),
      );
      expect(await done, id);
      expect(box.pending, isEmpty);
      expect(box.refused, isEmpty);
    });
  });

  test('un change se lit comme une opération et se supprime', () async {
    final id = await exchange();
    final snap = await db.doc('$_book/operations/$id').get();
    final op = Operation.fromMap(
      'b1',
      id,
      Map<String, Object?>.from(snap.data()!),
    );
    expect(op.kind, OpKind.change);
    await repo.delete(_ws, fin, op);
    expect(await balances(), [1000, 0]);
  });
}
