import 'document.dart';
import 'member.dart';
import 'money.dart';
import 'payment.dart';
import 'receipt.dart';
import 'report.dart';
import 'settlement.dart';

/// Facture d'un rapport et son règlement.
class InvoiceRow {
  const InvoiceRow(this.invoice, this.settlement);

  final Document invoice;

  /// Règlement connu à la sortie du rapport, et non à la fin de la période :
  /// un paiement encaissé après elle compte aussi.
  final Settlement settlement;
}

/// Factures et reçus datés d'une période, pour toute la radio.
class DocumentReport {
  const DocumentReport({
    required this.period,
    required this.invoices,
    required this.receipts,
    required this.invoiceTotals,
    required this.receiptTotals,
    required this.partial,
  });

  final ReportPeriod period;

  /// Factures par date, puis saisie, annulées comprises ; ni pro forma ni devis.
  final List<InvoiceRow> invoices;

  /// Reçus par date, puis saisie, annulés compris.
  final List<Receipt> receipts;

  /// Toujours les deux devises, jamais additionnées, sans les factures annulées.
  /// `paid` compte les trop-perçus, `due` additionne les restes à payer :
  /// `invoiced - paid` peut donc être inférieur à `due`.
  final Map<Currency, ({int invoiced, int paid, int due})> invoiceTotals;

  /// Toujours les deux devises, sans les reçus annulés.
  final Map<Currency, int> receiptTotals;

  /// Vrai si les données lues sont peut-être incomplètes.
  final bool partial;
}

/// Rapport des factures et reçus datés de [period] ; le reste est ignoré.
/// [payments] : tous les paiements de ces factures, quelle que soit leur date.
DocumentReport buildDocumentReport(
  ReportPeriod period,
  List<Document> docs,
  List<Payment> payments,
  List<Receipt> receipts, {
  bool partial = false,
}) {
  bool dated(int ms) => period.contains(dateFromMs(ms)!);

  final byDoc = <String, List<Payment>>{};
  for (final p in payments) {
    (byDoc[p.docId] ??= []).add(p);
  }
  final invoices = [
    for (final d in docs)
      if (d.type == DocType.invoice && dated(d.dateMs))
        InvoiceRow(d, settlementOf(d, byDoc[d.id] ?? const [])),
  ]..sort((a, b) => _byDate(_keyOf(a.invoice), _keyOf(b.invoice)));
  final listed =
      [
        for (final r in receipts)
          if (dated(r.dateMs)) r,
      ]..sort(
        (a, b) => _byDate(
          (a.dateMs, a.createdAt, a.id),
          (b.dateMs, b.createdAt, b.id),
        ),
      );

  final invoiceTotals = {
    for (final c in Currency.values) c: (invoiced: 0, paid: 0, due: 0),
  };
  for (final InvoiceRow(:invoice, :settlement) in invoices) {
    if (invoice.status == DocStatus.cancelled) continue;
    final t = invoiceTotals[invoice.currency]!;
    invoiceTotals[invoice.currency] = (
      invoiced: t.invoiced + settlement.totalCents,
      paid: t.paid + settlement.creditedCents,
      due: t.due + settlement.remainingCents,
    );
  }
  final receiptTotals = {for (final c in Currency.values) c: 0};
  for (final r in listed) {
    if (!r.isActive) continue;
    receiptTotals[r.currency] = receiptTotals[r.currency]! + r.amountCents;
  }
  return DocumentReport(
    period: period,
    invoices: invoices,
    receipts: listed,
    invoiceTotals: invoiceTotals,
    receiptTotals: receiptTotals,
    partial: partial,
  );
}

/// Jour, heure de saisie, identifiant.
typedef _Key = (int, int, String);

_Key _keyOf(Document d) => (d.dateMs, dateToMs(d.createdAt) ?? 0, d.id);

int _byDate(_Key a, _Key b) {
  final byDay = a.$1.compareTo(b.$1);
  if (byDay != 0) return byDay;
  final byEntry = a.$2.compareTo(b.$2);
  return byEntry != 0 ? byEntry : a.$3.compareTo(b.$3);
}
