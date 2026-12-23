import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/domain/categories.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/operation.dart';

Operation op({
  OpKind kind = OpKind.entree,
  Currency currency = Currency.usd,
  int amount = 50000,
  OpStatus status = OpStatus.active,
  String? transferId,
  String? paymentId,
  Currency? toCurrency,
  int? toAmount,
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
  transferId: transferId,
  paymentId: paymentId,
  toCurrency: toCurrency,
  toAmountCents: toAmount,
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

  Operation change({OpStatus status = OpStatus.active, String? transferId}) =>
      op(
        kind: OpKind.change,
        amount: 1000,
        toCurrency: Currency.cdf,
        toAmount: 2800000,
        status: status,
        transferId: transferId,
      );

  test('effectCents d\'un change : −10,00 \$ et +28 000,00 FC', () {
    expect(change().effectCents(Currency.usd), -1000);
    expect(change().effectCents(Currency.cdf), 2800000);
    final back = op(
      kind: OpKind.change,
      currency: Currency.cdf,
      amount: 2800000,
      toCurrency: Currency.usd,
      toAmount: 1000,
    );
    expect(back.effectCents(Currency.cdf), -2800000);
    expect(back.effectCents(Currency.usd), 1000);
    final gone = change(status: OpStatus.deleted);
    expect(gone.effectCents(Currency.usd), 0);
    expect(gone.effectCents(Currency.cdf), 0);
  });

  test('aller-retour d\'un change et du lien de transfert', () {
    final m = change(transferId: 't1').toMap();
    expect(m['kind'], 'exchange');
    expect(m['toCurrency'], 'CDF');
    expect(m['toAmountCents'], 2800000);
    expect(m['transferId'], 't1');
    final back = Operation.fromMap('b1', 'o1', m);
    expect(back.kind, OpKind.change);
    expect(back.toCurrency, Currency.cdf);
    expect(back.toAmountCents, 2800000);
    expect(back.transferId, 't1');
    expect(back.toMap(), m);
  });

  test('aller-retour du lien de paiement, écrit après transferId', () {
    final m = op(paymentId: 'p1').toMap();
    expect(m['paymentId'], 'p1');
    final keys = m.keys.toList();
    expect(keys.indexOf('paymentId'), keys.indexOf('transferId') + 1);
    final back = Operation.fromMap('b1', 'o1', m);
    expect(back.paymentId, 'p1');
    expect(back.toMap(), m);
  });

  test('hors change, transfert et paiement, les quatre clés sont nulles', () {
    final m = op().toMap();
    for (final key in [
      'transferId',
      'paymentId',
      'toCurrency',
      'toAmountCents',
    ]) {
      expect(m.containsKey(key), isTrue);
      expect(m[key], isNull);
    }
    final back = Operation.fromMap('b1', 'o1', m);
    expect(back.transferId, isNull);
    expect(back.paymentId, isNull);
    expect(back.toCurrency, isNull);
    expect(back.toAmountCents, isNull);
  });

  test('ce qui se modifie et ce qui se supprime', () {
    expect((op().canEdit, op().canDelete, op().canMove), (true, true, true));
    expect((change().canEdit, change().canDelete), (false, true));
    for (final o in [
      op(transferId: 't1'),
      op(paymentId: 'p1'),
      op(status: OpStatus.deleted),
      change(status: OpStatus.deleted),
    ]) {
      expect((o.canEdit, o.canDelete, o.canMove), (false, false, false));
    }
  });

  test('libellé et montants d\'un change', () {
    expect(
      operationLabel(OpKind.change, 'T', 1000, Currency.usd),
      'Change « T » de ${formatMoney(1000, Currency.usd)}',
    );
    // Un change nomme ses deux montants.
    expect(
      operationLabel(
        OpKind.change,
        'T',
        1000,
        Currency.usd,
        toCurrency: Currency.cdf,
        toAmountCents: 2800000,
      ),
      'Change « T » de ${formatMoney(1000, Currency.usd)} → '
      '${formatMoney(2800000, Currency.cdf)}',
    );
    expect(
      operationLabel(OpKind.sortie, 'T', 1000, Currency.usd),
      'Sortie « T » de ${formatMoney(1000, Currency.usd)}',
    );
    expect(
      change().amountText,
      '${formatMoney(1000, Currency.usd)} → '
      '${formatMoney(2800000, Currency.cdf)}',
    );
    expect(op().amountText, formatMoney(50000, Currency.usd));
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
