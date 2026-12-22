import 'package:flutter_test/flutter_test.dart';

import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/transfer.dart';

Transfer _t({
  Currency currency = Currency.usd,
  int amount = 1000,
  TransferStatus status = TransferStatus.sent,
}) => Transfer(
  id: 't1',
  fromBookId: 'b1',
  fromBookName: 'Caisse',
  toBookId: 'b2',
  toBookName: 'Studio',
  currency: currency,
  amountCents: amount,
  note: 'Achat',
  status: status,
  sentByUid: 'u1',
  sentByName: 'Awa',
  sentAtMs: 1700000000000,
  sendOpId: 'o1',
);

String _plain(String s) => s.replaceAll(RegExp('[\u00a0\u202f]'), ' ');

void main() {
  test('aller-retour : envoyé, reçu, annulé', () {
    final sent = _t().toMap();
    final maps = [
      sent,
      {
        ...sent,
        'status': 'received',
        'receiveOpId': 'o2',
        'receivedByUid': 'u2',
        'receivedByName': 'Ben',
        'receivedAtMs': 1700000000001,
      },
      {
        ...sent,
        'status': 'cancelled',
        'cancelOpId': 'o3',
        'cancelledByUid': 'u3',
        'cancelledByName': 'Chef',
        'cancelledAtMs': 1700000000002,
      },
    ];
    for (final (i, map) in maps.indexed) {
      final t = Transfer.fromMap('t1', map);
      expect(t.id, 't1');
      expect(t.status, TransferStatus.values[i]);
      expect(t.toMap(), map);
    }
  });

  test('statut ou devise inconnus, champ absent : illisible', () {
    final map = _t().toMap();
    for (final bad in <Map<String, Object?>>[
      {...map, 'status': 'autre'},
      {...map, 'currency': 'EUR'},
      {...map, 'amountCents': null},
      {...map, 'amountCents': '1000'},
      {...map}..remove('toBookId'),
      {...map}..remove('status'),
    ]) {
      expect(() => Transfer.fromMap('t1', bad), throwsA(isA<Error>()));
    }
  });

  test('titres des jambes et libellés', () {
    final t = _t();
    expect(t.sendTitle, 'Transfert vers Studio');
    expect(t.receiveTitle, 'Transfert depuis Caisse');
    expect(t.cancelTitle, 'Annulation du transfert vers Studio');
    expect(_plain(t.sendLabel), 'Transfert vers « Studio » de 10,00 \$');
    expect(_plain(t.receiveLabel), 'Transfert depuis « Caisse » de 10,00 \$');
    expect(
      _plain(t.cancelLabel),
      'Annulation du transfert vers « Studio » de 10,00 \$',
    );
  });

  test('en transit : transferts envoyés seulement, par devise', () {
    final list = [
      _t(),
      _t(amount: 250),
      _t(currency: Currency.cdf, amount: 700),
      _t(status: TransferStatus.received),
      _t(status: TransferStatus.cancelled),
    ];
    expect(inTransitCents(list, Currency.usd), 1250);
    expect(inTransitCents(list, Currency.cdf), 700);
    expect(inTransitCents(const [], Currency.cdf), 0);
  });
}
