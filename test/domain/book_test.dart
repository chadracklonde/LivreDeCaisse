import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/domain/book.dart';
import 'package:livre_de_caisse/domain/money.dart';

void main() {
  test('BookType : libellés français', () {
    expect(BookType.caisseBanque.labelFr, 'Caisse / Banque');
    expect(BookType.reserveEpargne.labelFr, 'Réserve / Épargne');
    expect(BookType.caisseEspeces.labelFr, 'Caisse espèces');
    expect(BookType.capitalProjets.labelFr, 'Capital / Projets');
  });

  test('toCreateMap : solde = ouverture, sans lastOpId', () {
    final b = Book(
      id: 'b1',
      name: 'Caisse principale',
      type: BookType.caisseEspeces,
      color: 0xFF112233,
      archived: false,
      openingUsdCents: 150000,
      openingCdfCents: 4200,
      balanceUsdCents: 150000,
      balanceCdfCents: 4200,
      createdAt: DateTime.utc(2026, 12, 21),
    );
    final m = b.toCreateMap(lastAuditId: 'a1');
    expect(m['balanceUsdCents'], m['openingUsdCents']);
    expect(m['balanceCdfCents'], m['openingCdfCents']);
    expect(m['lastAuditId'], 'a1');
    expect(m.containsKey('lastOpId'), isFalse);
    expect(m['type'], 'caisseEspeces');
    expect(m['createdAt'], DateTime.utc(2026, 12, 21).millisecondsSinceEpoch);
  });

  test('aller-retour toCreateMap / fromMap, clés inconnues ignorées', () {
    final b = Book(
      id: 'b1',
      name: 'Banque',
      type: BookType.caisseBanque,
      color: 0xFF445566,
      archived: true,
      openingUsdCents: 10,
      openingCdfCents: 20,
      balanceUsdCents: 10,
      balanceCdfCents: 20,
      createdAt: DateTime.utc(2026, 1, 2, 3),
    );
    final map = {...b.toCreateMap(lastAuditId: 'a'), 'lastOpId': 'o9'};
    final back = Book.fromMap('b1', map);
    expect(back.name, 'Banque');
    expect(back.type, BookType.caisseBanque);
    expect(back.color, 0xFF445566);
    expect(back.archived, isTrue);
    expect(back.balanceIn(Currency.usd), 10);
    expect(back.balanceIn(Currency.cdf), 20);
    expect(back.createdAt, DateTime.utc(2026, 1, 2, 3));
    expect(back.lastOpId, 'o9');
    // Lu, jamais réécrit.
    expect(back.toCreateMap(lastAuditId: 'a').containsKey('lastOpId'), isFalse);
  });

  test('fromMap : solde mis à jour distinct de l\'ouverture', () {
    final b = Book.fromMap('b', {
      'name': 'X',
      'type': 'reserveEpargne',
      'color': 1,
      'archived': false,
      'openingUsdCents': 100,
      'openingCdfCents': 0,
      'balanceUsdCents': 350,
      'balanceCdfCents': -300,
      'createdAt': 0,
    });
    expect(b.balanceIn(Currency.usd), 350);
    expect(b.balanceIn(Currency.cdf), -300);
  });
}
