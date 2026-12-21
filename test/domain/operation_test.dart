import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/domain/categories.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/operation.dart';

Operation op({
  OpKind kind = OpKind.entree,
  Currency currency = Currency.usd,
  int amount = 50000,
  OpStatus status = OpStatus.active,
}) => Operation(
  id: 'o1',
  bookId: 'b1',
  kind: kind,
  title: 'Vente',
  currency: currency,
  amountCents: amount,
  rateX100: 284550,
  date: DateTime.utc(2026, 12, 21),
  categoryId: 'ventesRecettes',
  note: 'n',
  status: status,
  createdByUid: 'u1',
  createdByName: 'Awa',
  createdAt: DateTime.utc(2026, 12, 21, 8),
  createdAsInterim: false,
  updatedAt: null,
  lastAuditId: null,
  hasAttachment: false,
  rev: 1,
);

void main() {
  test('effectCents', () {
    expect(op().effectCents(Currency.usd), 50000);
    expect(op().effectCents(Currency.cdf), 0);
    final out = op(kind: OpKind.sortie, currency: Currency.cdf, amount: 300);
    expect(out.effectCents(Currency.cdf), -300);
    expect(out.effectCents(Currency.usd), 0);
    final del = op(status: OpStatus.deleted);
    expect(del.effectCents(Currency.usd), 0);
    expect(del.effectCents(Currency.cdf), 0);
  });

  test('toMap : clés du document', () {
    final m = op(kind: OpKind.sortie).toMap();
    expect(m['kind'], 'out');
    expect(m['status'], 'active');
    expect(m['currency'], 'USD');
    expect(m['date'], DateTime.utc(2026, 12, 21).millisecondsSinceEpoch);
    expect(m['updatedAt'], isNull);
    expect(m['lastAuditId'], isNull);
    expect(m['rev'], 1);
    expect(m['hasAttachment'], false);
    expect(m.containsKey('id'), isFalse);
    expect(m.containsKey('bookId'), isFalse);
  });

  test('aller-retour toMap / fromMap', () {
    final o = op(kind: OpKind.entree).toMap();
    expect(o['kind'], 'in');
    final back = Operation.fromMap('b1', 'o1', {
      ...o,
      'status': 'deleted',
      'updatedAt': 1000,
      'lastAuditId': 'a7',
      'rev': 3,
    });
    expect(back.id, 'o1');
    expect(back.bookId, 'b1');
    expect(back.kind, OpKind.entree);
    expect(back.status, OpStatus.deleted);
    expect(back.currency, Currency.usd);
    expect(back.amountCents, 50000);
    expect(back.rateX100, 284550);
    expect(back.date, DateTime.utc(2026, 12, 21));
    expect(back.createdAt, DateTime.utc(2026, 12, 21, 8));
    expect(
      back.updatedAt,
      DateTime.fromMillisecondsSinceEpoch(1000, isUtc: true),
    );
    expect(back.lastAuditId, 'a7');
    expect(back.rev, 3);
    expect(back.createdByName, 'Awa');
  });

  test('monthRange', () {
    final r = monthRange(2026, 12);
    expect(r.from, DateTime.utc(2026, 12, 1));
    expect(r.to, DateTime.utc(2027, 1, 1));
    expect(monthRange(2026, 3).to, DateTime.utc(2026, 4, 1));
  });

  test('dayStart', () {
    // Le jour écrit au calendrier, quel que soit le fuseau de l'appareil.
    for (final d in [
      DateTime(2026, 12, 1),
      DateTime(2026, 12, 1, 0, 30),
      DateTime(2026, 12, 1, 23, 59),
      DateTime.utc(2026, 12, 1),
    ]) {
      expect(dayStart(d), DateTime.utc(2026, 12, 1));
      expect(dayStart(d).millisecondsSinceEpoch % 86400000, 0);
    }
  });

  test('formatDay : le jour du calendrier, sans conversion', () {
    expect(formatDay(DateTime.utc(2026, 12, 1)), '01/12/2026');
    expect(formatDay(DateTime.utc(2026, 12, 31, 23, 59)), '31/12/2026');
  });

  group('categories', () {
    test('12 catégories aux identifiants uniques', () {
      expect(categories.length, 12);
      expect(categories.map((c) => c.id).toSet().length, 12);
      expect(categories.first.id, 'loyerLocaux');
      expect(categories.last.id, 'autre');
    });
    test('categoryById', () {
      expect(categoryById('autre').labelFr, 'Autre');
      expect(categoryById('loyerLocaux').labelFr, 'Loyer & Locaux');
      expect(() => categoryById('inconnue'), throwsArgumentError);
    });
  });
}
