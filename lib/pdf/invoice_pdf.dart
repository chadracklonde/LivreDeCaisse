import 'dart:math';
import 'dart:typed_data';

import '../domain/amount_words.dart';
import '../domain/doc_settings.dart';
import '../domain/document.dart';
import '../domain/document_math.dart';
import '../domain/money.dart';
import '../domain/organization.dart';
import '../domain/payment.dart';
import '../domain/settlement.dart';
import 'doc_table.dart';
import 'fonts.dart';
import 'letterhead.dart';
import 'qr_box.dart';
import 'seal_choice.dart';

export 'doc_table.dart' show pdfMoney, pdfQuantity;

/// Ligne d'article : quantité, désignation (réduite si elle est longue, jamais
/// coupée), prix unitaire et total.
TableBlock lineBlock(DocLine line, Currency currency, PdfFonts fonts) {
  final qty = pdfQuantity(line.qtyHundredths, line.unit);
  final unitPrice = pdfMoney(line.unitPriceCents, currency);
  final total = pdfMoney(line.totalCents, currency);
  final text = fitLines(
    line.designation,
    fonts.italic,
    size: tableTextSize,
    minSize: 7,
    maxWidth: designationWidth,
    maxLines: 10,
  );
  final lineHeight = text.size * 1.2;
  return TableBlock(
    text.lines.length * lineHeight + tableRowGap,
    (top) => [
      tableCell(qty, 0, top, fonts.regular),
      for (final (i, l) in text.lines.indexed)
        textAt(
          l,
          tableCols[1] + tableCellPad,
          top + i * lineHeight,
          fonts.italic,
          text.size,
        ),
      tableCell(unitPrice, 2, top, fonts.regular),
      tableCell(total, 3, top, fonts.regular),
    ],
  );
}

/// Paiements écrits un par un sur une facture ; les plus anciens sont réunis en
/// une ligne.
const maxPrintedPayments = 5;

/// Lignes à écrire sous le total de la facture [doc] : ses paiements, le reste
/// à payer et l'avoir accepté. Vide sans paiement actif, et pour un document
/// qui ne se règle pas (pro forma, facture annulée).
///
/// [payments] : du plus ancien au plus récent, annulés compris ; ceux-ci ne
/// sont pas écrits. Un excédent à examiner n'est pas écrit non plus : c'est une
/// question interne.
List<TableSum> paymentSums(Document doc, List<Payment> payments) {
  if (doc.type != DocType.invoice || doc.status == DocStatus.cancelled) {
    return const [];
  }
  final settlement = settlementOf(doc, payments);
  if (settlement.activeCount == 0) return const [];

  final counted = <Payment>[], others = <Payment>[];
  for (final p in payments) {
    if (!p.isActive) continue;
    (p.creditCurrency == doc.currency ? counted : others).add(p);
  }
  final hidden = max(0, counted.length - maxPrintedPayments);
  String paid(Iterable<Payment> list) =>
      pdfMoney(-_creditedCents(list), doc.currency);
  return [
    if (hidden > 0)
      (
        label: 'Paiements précédents ($hidden)',
        value: paid(counted.take(hidden)),
        bold: false,
      ),
    for (final p in counted.skip(hidden))
      (label: _paidLabel(p), value: paid([p]), bold: false),
    (
      label: 'Reste à payer',
      value: pdfMoney(settlement.remainingCents, doc.currency),
      bold: true,
    ),
    if (settlement.overpaidCents > 0 && !settlement.excessToReview)
      (
        label: 'Trop-perçu (avoir)',
        value: pdfMoney(settlement.overpaidCents, doc.currency),
        bold: false,
      ),
    // Il n'y a que deux devises : tous ceux-ci sont dans la même.
    if (others.isNotEmpty)
      (
        label: others.length == 1
            ? 'Paiement (autre devise) non déduit du reste'
            : '${others.length} paiements (autre devise) non déduits du reste',
        value: pdfMoney(_creditedCents(others), others.first.creditCurrency),
        bold: false,
      ),
  ];
}

int _creditedCents(Iterable<Payment> payments) =>
    payments.fold(0, (sum, p) => sum + p.creditCents);

/// Le montant reçu est écrit quand il n'est pas dans la devise de la facture.
String _paidLabel(Payment p) {
  final received = p.currency == p.creditCurrency
      ? ''
      : ', ${formatMoney(p.amountCents, p.currency)}';
  return 'Payé le ${pdfDate(p.dateMs)} (${p.method.labelFr}$received)';
}

/// PDF A4 d'une facture ou d'une facture pro forma, fabriqué sur l'appareil.
///
/// [draft] : filigrane « BROUILLON ». Un document annulé porte « ANNULÉE » sur
/// chaque page et n'est jamais un brouillon. [seals] : cachet et signatures à
/// dessiner, jamais sur un brouillon ni un document annulé ; les noms et
/// fonctions restent toujours. [payments] : paiements de la
/// facture, annulés compris, du plus ancien au plus récent (voir
/// [paymentSums]). [paymentsOmitted] : ils ne sont pas confirmés ; aucun n'est
/// écrit, et une facture le dit. [qr] : voir [renderTablePdf].
Future<Uint8List> buildInvoicePdf({
  required Document doc,
  required Organization org,
  required Branding branding,
  required DocSettings settings,
  bool draft = false,
  SealChoice seals = SealChoice.none,
  List<Payment> payments = const [],
  bool paymentsOmitted = false,
  QrState qr = QrState.unconfirmed,
}) async {
  if (doc.type == DocType.quote) {
    throw ArgumentError.value(doc.type, 'doc.type', 'Facture ou pro forma');
  }
  final fonts = await loadPdfFonts();
  final images = await loadPdfImages(
    branding,
    seals: sealsOn(doc, seals, draft: draft),
  );

  final known = paymentsOmitted ? const <Payment>[] : payments;
  // Le total seul se lirait « rien n'est payé » ; un brouillon ne sait pas ce
  // qui l'est. Une facture annulée ne se règle plus.
  final notJoined =
      doc.type == DocType.invoice &&
      doc.status != DocStatus.cancelled &&
      (paymentsOmitted || known.isEmpty && isDraftPdf(doc, draft: draft));

  String money(int cents) => pdfMoney(cents, doc.currency);
  final sums = <TableSum>[
    if (doc.discountCents > 0) ...[
      (label: 'Sous-total', value: money(subtotalCents(doc)), bold: false),
      (label: 'Remise', value: money(-doc.discountCents), bold: false),
    ],
    (label: 'Total', value: money(doc.totalCents), bold: true),
    ...paymentSums(doc, known),
  ];
  final notes = [
    if (doc.dueMs case final due? when doc.type == DocType.invoice)
      PdfNote('Échéance : ${pdfDate(due)}', fonts),
    if (doc.showWords)
      PdfNote(
        amountInWordsSentence(doc.type, doc.totalCents, doc.currency),
        fonts,
      ),
    ...conditionNotes(doc, fonts),
    if (doc.footnote.trim().isNotEmpty) PdfNote(doc.footnote, fonts),
    if (notJoined) PdfNote('Paiements non joints à cette copie.', fonts),
  ];

  return renderTablePdf(
    doc: doc,
    org: org,
    settings: settings,
    fonts: fonts,
    images: images,
    opening: buildOpening(
      doc: doc,
      org: org,
      fonts: fonts,
      images: images,
      title: doc.type.label,
      number: doc.number,
    ),
    blocks: [for (final l in doc.lines) lineBlock(l, doc.currency, fonts)],
    sums: sums,
    notes: notes,
    draft: draft,
    qr: qr,
  );
}
