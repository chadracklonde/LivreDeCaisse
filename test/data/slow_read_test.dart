import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:livre_de_caisse/data/cash_services.dart';
import 'package:livre_de_caisse/data/outbox.dart';
import 'package:livre_de_caisse/domain/book.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/domain/transfer.dart';

import '../helpers/scripted_firestore.dart';

// Une lecture qui ne répond pas ne doit ni retenir ni faire perdre une saisie
// que l'écran annonce déjà.

const _ws = 'w1';
const _fin = Member(
  uid: 'fin',
  displayName: 'Awa',
  email: 'awa@radio.cd',
  role: Role.chargeFinances,
  bookIds: ['b1', 'b2'],
);

Book _book(String id, String name) => Book(
  id: id,
  name: name,
  type: BookType.caisseEspeces,
  color: 1,
  archived: false,
  openingUsdCents: 0,
  openingCdfCents: 0,
  balanceUsdCents: 0,
  balanceCdfCents: 0,
  createdAt: DateTime.utc(2026, 1, 1),
);

const _t = Transfer(
  id: 't1',
  fromBookId: 'b1',
  fromBookName: 'Caisse',
  toBookId: 'b2',
  toBookName: 'Studio',
  currency: Currency.usd,
  amountCents: 1000,
  note: '',
  status: TransferStatus.sent,
  sentByUid: 'u',
  sentByName: 'Ben',
  sentAtMs: 1700000000000,
  sendOpId: 'o1',
);

void main() {
  late SharedPreferences prefs;
  late ScriptedFirestore db;
  late Outbox box;
  late CashServices cash;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    db = ScriptedFirestore()..getHangs = true;
    box = Outbox(prefs);
    cash = CashServices.fromFirestore(db, outbox: box);
  });

  final date = DateTime(2026, 12, 21);
  final steps = <String, (String, Future<void> Function())>{
    'recevoir': (
      'b2',
      () => cash.transfers.receive(
        _ws,
        _fin,
        _t,
        to: _book('b2', 'Studio'),
        rateX100: 280000,
        date: date,
      ),
    ),
    'annuler': (
      'b1',
      () => cash.transfers.cancel(
        _ws,
        _fin,
        _t,
        from: _book('b1', 'Caisse'),
        rateX100: 280000,
        date: date,
      ),
    ),
    'changer': (
      'b1',
      () => cash.operations.recordExchange(
        _ws,
        _fin,
        bookId: 'b1',
        bookName: 'Caisse',
        from: Currency.usd,
        fromAmountCents: 1000,
        to: Currency.cdf,
        toAmountCents: 2800000,
        rateX100: 280000,
        date: date,
      ),
    ),
  };

  for (final MapEntry(key: name, value: (book, step)) in steps.entries) {
    test(
      '$name : en file avant toute lecture, puis remis quand même',
      () async {
        unawaited(step());
        await pumpEventQueue();
        // Application fermée maintenant : la saisie est retrouvée au retour.
        await prefs.reload();
        final e = Outbox(prefs).pending.single;
        expect((e.bookId, e.byUid), (book, 'fin'));

        await Future<void>.delayed(const Duration(milliseconds: 800));
        expect(db.commits, hasLength(1));
        expect(
          db.commits.single,
          contains('workspaces/$_ws/books/$book/operations/${e.opId}'),
        );
        expect(box.pending, hasLength(1));
        expect(cash.pendingWrites.current, 1);
      },
    );
  }
}
