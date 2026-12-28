import 'dart:typed_data';

import 'package:pdf/widgets.dart' as pw;

import '../domain/amount_words.dart';
import '../domain/doc_settings.dart';
import '../domain/document.dart';
import '../domain/money.dart';
import '../domain/organization.dart';
import 'doc_table.dart';
import 'fonts.dart';
import 'invoice_pdf.dart';
import 'letterhead.dart';
import 'qr_box.dart';
import 'seal_choice.dart';

/// Titre d'un devis quand aucun titre libre n'est saisi.
const defaultQuoteTitle = 'ÉTAT DE BESOIN';

/// Lettre d'une rubrique : 0 → `A`, 25 → `Z`.
String sectionLetter(int index) => String.fromCharCode(0x41 + index);

/// Blocs mis bout à bout, sans coupure possible entre eux.
TableBlock _stack(List<TableBlock> parts) =>
    TableBlock(parts.fold(0.0, (h, b) => h + b.height), (top) {
      final out = <pw.Widget>[];
      var y = top;
      for (final b in parts) {
        out.addAll(b.paint(y));
        y += b.height;
      }
      return out;
    });

/// Intitulé d'une rubrique, dans la colonne Désignation : « A. Matériel ».
TableBlock _headingBlock(String letter, String name, PdfFonts fonts) {
  final text = fitLines(
    '$letter. ${name.trim()}',
    fonts.bold,
    size: tableTextSize,
    minSize: 8,
    maxWidth: designationWidth,
    maxLines: 3,
  );
  final lineHeight = text.size * 1.2;
  return TableBlock(
    text.lines.length * lineHeight + tableRowGap,
    (top) => [
      for (final (i, l) in text.lines.indexed)
        textAt(
          l,
          tableCols[1] + tableCellPad,
          top + i * lineHeight,
          fonts.bold,
          text.size,
        ),
    ],
  );
}

/// « Sous-total A » à droite de la colonne Désignation, le montant en P.T.
TableBlock _subtotalBlock(
  String letter,
  int cents,
  Currency currency,
  PdfFonts fonts,
) {
  final label = 'Sous-total $letter';
  return TableBlock(
    tableTextSize * 1.2 + tableRowGap,
    (top) => [
      textRight(
        label,
        tableCols[2] - tableCellPad,
        top,
        fonts.boldItalic,
        tableTextSize,
      ),
      tableCell(pdfMoney(cents, currency), 3, top, fonts.bold),
    ],
  );
}

/// Les blocs du tableau : pour chaque rubrique, son intitulé avec le premier
/// article, les articles, puis le dernier article avec le sous-total, de sorte
/// qu'un intitulé ou un sous-total ne se retrouve jamais seul en bas ou en
/// haut d'une page.
List<TableBlock> quoteBlocks(Document doc, PdfFonts fonts) {
  final blocks = <TableBlock>[];
  for (final (s, section) in doc.sections.indexed) {
    final letter = sectionLetter(s);
    // Un nom vide n'imprime pas d'intitulé : les lignes et le sous-total
    // restent groupés.
    final heading = section.name.trim().isEmpty
        ? null
        : _headingBlock(letter, section.name, fonts);
    final items = [
      for (final l in section.items) lineBlock(l, doc.currency, fonts),
    ];
    final subtotal = _subtotalBlock(
      letter,
      section.subtotalCents,
      doc.currency,
      fonts,
    );
    if (items.isEmpty) {
      blocks.add(_stack([?heading, subtotal]));
    } else if (items.length == 1) {
      blocks.add(_stack([?heading, items.first, subtotal]));
    } else {
      blocks
        ..add(_stack([?heading, items.first]))
        ..addAll(items.sublist(1, items.length - 1))
        ..add(_stack([items.last, subtotal]));
    }
  }
  return blocks;
}

/// PDF A4 d'un devis (ou état de besoin), fabriqué sur l'appareil : titre
/// libre, objet, introduction, rubriques A, B… avec leur sous-total, « TOTAL
/// GÉNÉRAL » et date de validité. Ni remise ni acompte.
///
/// [draft], [seals] et la marque d'annulation : comme `buildInvoicePdf`.
Future<Uint8List> buildQuotePdf({
  required Document doc,
  required Organization org,
  required Branding branding,
  required DocSettings settings,
  bool draft = false,
  SealChoice seals = SealChoice.none,
  QrState qr = QrState.unconfirmed,
}) async {
  if (doc.type != DocType.quote) {
    throw ArgumentError.value(doc.type, 'doc.type', 'Devis');
  }
  final fonts = await loadPdfFonts();
  final images = await loadPdfImages(
    branding,
    seals: sealsOn(doc, seals, draft: draft),
  );

  final title = doc.title.trim().isEmpty ? defaultQuoteTitle : doc.title.trim();
  final until = doc.validUntilMs;
  final notes = [
    if (doc.showWords)
      PdfNote(
        amountInWordsSentence(doc.type, doc.totalCents, doc.currency),
        fonts,
      ),
    if (until != null)
      PdfNote('Offre valable jusqu’au ${pdfDate(until)}.', fonts),
    ...conditionNotes(doc, fonts),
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
      title: title,
      number: doc.number,
      extras: [
        if (doc.subject.trim().isNotEmpty)
          OpeningExtra(label: 'Objet :', text: doc.subject.trim()),
        if (doc.intro.trim().isNotEmpty)
          OpeningExtra(text: doc.intro.trim(), italic: true),
      ],
    ),
    blocks: quoteBlocks(doc, fonts),
    sums: [
      (
        label: 'TOTAL GÉNÉRAL',
        value: pdfMoney(doc.totalCents, doc.currency),
        bold: true,
      ),
    ],
    notes: notes,
    draft: draft,
    qr: qr,
  );
}
