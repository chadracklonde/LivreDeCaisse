import 'package:flutter_test/flutter_test.dart';

import 'package:livre_de_caisse/domain/document.dart';
import 'package:livre_de_caisse/domain/document_report.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/report.dart';
import 'package:livre_de_caisse/domain/settlement.dart';

import 'doc_fixtures.dart';
import 'payment_fixtures.dart';
import 'receipt_fixtures.dart';

void main() {
  final period = ReportPeriod.month(2026, 12);

  test('factures : pro forma absente, annulée hors des totaux, devises à '
      'part', () {
    final r = buildDocumentReport(
      period,
      [
        doc(id: 'usd', lines: [line(100, 18000)]),
        doc(id: 'cdf', currency: Currency.cdf, lines: [line(100, 500000)]),
        doc(id: 'annulee', status: DocStatus.cancelled),
        doc(id: 'proforma', type: DocType.proforma),
        doc(id: 'devis', type: DocType.quote),
      ],
      [
        pay(id: 'p1', docId: 'usd', amountCents: 10000),
        pay(id: 'p2', docId: 'usd', amountCents: 3000, cancelled: true),
        pay(id: 'p3', docId: 'annulee', amountCents: 700),
      ],
      const [],
    );
    expect(
      {for (final i in r.invoices) i.invoice.id: i.settlement.status},
      {
        'usd': SettlementStatus.partial,
        'cdf': SettlementStatus.unpaid,
        'annulee': SettlementStatus.partial,
      },
    );
    expect(r.invoiceTotals, {
      Currency.usd: (invoiced: 18000, paid: 10000, due: 8000),
      Currency.cdf: (invoiced: 500000, paid: 0, due: 500000),
    });
    expect(r.partial, isFalse);
  });

  test('un trop-perçu ne réduit pas ce que doit une autre facture', () {
    final r = buildDocumentReport(
      period,
      [
        doc(id: 'a', lines: [line(100, 1000)]),
        doc(id: 'b', lines: [line(100, 2000)]),
      ],
      [pay(docId: 'a', amountCents: 1500)],
      const [],
    );
    expect(r.invoiceTotals[Currency.usd], (
      invoiced: 3000,
      paid: 1500,
      due: 2000,
    ));
  });

  test('un reçu annulé est listé, hors des totaux', () {
    final r = buildDocumentReport(period, const [], const [], [
      receipt(id: 'a-1', amountCents: 5000),
      receipt(id: 'b-1', amountCents: 900, cancelled: true),
      receipt(id: 'c-1', amountCents: 70000, currency: Currency.cdf),
    ]);
    expect(r.receipts, hasLength(3));
    expect(r.receiptTotals, {Currency.usd: 5000, Currency.cdf: 70000});
  });

  test('par date, sans rien hors de la période', () {
    final r = buildDocumentReport(
      period,
      [
        doc(id: 'd31', dateMs: day(2026, 12, 31)),
        doc(id: 'janvier', dateMs: day(2027, 1, 1)),
        doc(id: 'd1', dateMs: day(2026, 12, 1)),
        doc(id: 'novembre', dateMs: day(2026, 11, 30)),
      ],
      const [],
      [
        receipt(id: 'r31', dateMs: day(2026, 12, 31)),
        receipt(id: 'janvier', dateMs: day(2027, 1, 1)),
        receipt(id: 'r1', dateMs: day(2026, 12, 1)),
      ],
      partial: true,
    );
    expect(r.invoices.map((i) => i.invoice.id), ['d1', 'd31']);
    expect(r.receipts.map((x) => x.id), ['r1', 'r31']);
    expect(r.partial, isTrue);
  });
}
