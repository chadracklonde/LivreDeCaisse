import 'dart:typed_data';

import '../domain/amount_words.dart';
import '../domain/doc_settings.dart';
import '../domain/document.dart';
import '../domain/document_math.dart';
import '../domain/money.dart';
import '../domain/organization.dart';
import 'doc_table.dart';
import 'fonts.dart';
import 'letterhead.dart';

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

/// PDF A4 d'une facture ou d'une facture pro forma, fabriqué sur l'appareil.
///
/// [draft] : filigrane « BROUILLON », sans cachet ni signatures. Un document
/// annulé porte « ANNULÉE » sur chaque page et n'est jamais un brouillon.
/// [embedSeals] à faux (version web) : le cachet et les signatures ne sont ni
/// lus ni dessinés ; les noms et fonctions restent.
Future<Uint8List> buildInvoicePdf({
  required Document doc,
  required Organization org,
  required Branding branding,
  required DocSettings settings,
  bool draft = false,
  bool embedSeals = true,
}) async {
  if (doc.type == DocType.quote) {
    throw ArgumentError.value(doc.type, 'doc.type', 'Facture ou pro forma');
  }
  final fonts = await loadPdfFonts();
  final images = await loadPdfImages(
    branding,
    seals: embedSeals && !isDraftPdf(doc, draft: draft),
  );

  String money(int cents) => pdfMoney(cents, doc.currency);
  final sums = <TableSum>[
    if (doc.discountCents > 0) ...[
      (label: 'Sous-total', value: money(subtotalCents(doc)), bold: false),
      (label: 'Remise', value: money(-doc.discountCents), bold: false),
    ],
    (label: 'Total', value: money(doc.totalCents), bold: true),
    if (doc.depositCents > 0) ...[
      (label: 'Acompte versé', value: money(-doc.depositCents), bold: false),
      (label: 'Reste à payer', value: money(remainingCents(doc)), bold: true),
    ],
  ];
  final notes = [
    if (doc.showWords)
      PdfNote(
        amountInWordsSentence(doc.type, doc.totalCents, doc.currency),
        fonts,
      ),
    if (doc.footnote.trim().isNotEmpty) PdfNote(doc.footnote, fonts),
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
  );
}
