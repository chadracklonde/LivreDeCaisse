import 'dart:math' as math;
import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../domain/amount_words.dart';
import '../domain/doc_settings.dart';
import '../domain/document.dart';
import '../domain/document_math.dart';
import '../domain/money.dart';
import '../domain/organization.dart';
import 'fonts.dart';
import 'letterhead.dart';
import 'paginate.dart';

/// Montant tel que sur les modèles, avec le code de la devise et sans
/// centimes nuls : `180 USD`, `1 250,50 USD`.
String pdfMoney(int cents, Currency currency) {
  final number = formatMoney(cents, currency)
      .replaceFirst(currency.symbol, '')
      .trim()
      .replaceFirst(RegExp(r',00$'), '')
      .replaceAll(RegExp(r'\s'), '\u00A0');
  return '$number\u00A0${currency.code}';
}

/// Quantité en centièmes : 6000 → `60`, 250 et « m » → `2,5 m`.
String pdfQuantity(int hundredths, String unit) {
  final frac = (hundredths % 100)
      .toString()
      .padLeft(2, '0')
      .replaceFirst(RegExp(r'0+$'), '');
  final number = '${hundredths ~/ 100}${frac.isEmpty ? '' : ',$frac'}';
  return unit.trim().isEmpty ? number : '$number ${unit.trim()}';
}

/// `jj/mm/aaaa` du jour stocké à minuit UTC.
String _date(int ms) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(d.day)}/${two(d.month)}/${d.year}';
}

/// Filets verticaux du tableau : Qté, Désignation, P.U, P.T.
const _cols = [pageLeft, 103.0, 300.0, 419.0, pageRight];
const _size = 10.5;
const _cellPad = 6.0;
const _headHeight = 14.5;
const _bodyPad = 8.0;
const _rowGap = 8.0;
const _sumHeight = 17.0;

/// Corps du tableau quand il a de la place : 8 lignes de 36 points, la hauteur
/// du cadre sur le modèle.
const _minBody = 8 * 36.0;

const _noteSize = 9.5;

/// Haut du tableau à partir de la deuxième page, et bas de page.
const _nextTableTop = 40.0;
const _openBottom = pageHeight - 45;

class _Row {
  _Row(DocLine line, Currency currency, PdfFonts fonts)
    : qty = pdfQuantity(line.qtyHundredths, line.unit),
      unitPrice = pdfMoney(line.unitPriceCents, currency),
      total = pdfMoney(line.totalCents, currency),
      text = fitLines(
        line.designation,
        fonts.italic,
        size: _size,
        minSize: 7,
        maxWidth: _cols[2] - _cols[1] - 2 * _cellPad,
        maxLines: 10,
      );

  final String qty, unitPrice, total;
  final ({List<String> lines, double size}) text;

  double get lineHeight => text.size * 1.2;
  double get height => text.lines.length * lineHeight + _rowGap;
}

/// Texte sous le tableau (montant en lettres, mention libre).
class _Note {
  _Note(String text, PdfFonts fonts)
    : _text = fitLines(
        text,
        fonts.italic,
        size: _noteSize,
        minSize: 7,
        maxWidth: pageRight - pageLeft,
        maxLines: 5,
      );

  final ({List<String> lines, double size}) _text;

  double get _line => _text.size * 1.2;
  double get height => 5 + _text.lines.length * _line;

  List<pw.Widget> widgets(double top, PdfFonts fonts) => [
    for (final (i, l) in _text.lines.indexed)
      textAt(l, pageLeft, top + 5 + i * _line, fonts.italic, _text.size),
  ];
}

/// PDF A4 d'une facture ou d'une facture pro forma, fabriqué sur l'appareil.
///
/// [draft] : filigrane « BROUILLON », sans cachet ni signatures. [embedSeals]
/// à faux (version web) : le cachet et les signatures ne sont ni lus ni
/// dessinés ; les noms et fonctions restent.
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
  final images = await loadPdfImages(branding, seals: embedSeals && !draft);

  String money(int cents) => pdfMoney(cents, doc.currency);
  final rows = [for (final l in doc.lines) _Row(l, doc.currency, fonts)];
  final sums = <({String label, String value, bool bold})>[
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
      _Note(
        amountInWordsSentence(doc.type, doc.totalCents, doc.currency),
        fonts,
      ),
    if (doc.footnote.trim().isNotEmpty) _Note(doc.footnote, fonts),
  ];

  final opening = _buildOpening(doc, org, fonts, images);
  final footer = buildFooter(org, fonts);

  // Bas du corps du tableau quand le total, les textes, les signatures et le
  // pied de page suivent.
  final lastBottom =
      footer.top -
      8 -
      signOffHeight -
      notes.fold(0.0, (h, n) => h + n.height) -
      sums.length * _sumHeight;
  final firstBody = opening.bottom + _headHeight;
  const nextBody = _nextTableTop + _headHeight;
  final pages = paginateRows(
    [for (final r in rows) r.height],
    PageCaps(
      firstLast: lastBottom - firstBody - _bodyPad,
      firstNonLast: _openBottom - firstBody - _bodyPad,
      otherLast: lastBottom - nextBody - _bodyPad,
      otherNonLast: _openBottom - nextBody - _bodyPad,
    ),
  );

  final pdf = pw.Document(
    title: '${doc.type.label} ${doc.number}',
    author: org.legalName,
    creator: 'Livre de Caisse',
  );
  for (final (p, page) in pages.indexed) {
    final last = p == pages.length - 1;
    final tableTop = p == 0 ? opening.bottom : _nextTableTop;
    final bodyTop = tableTop + _headHeight;
    final widgets = <pw.Widget>[if (p == 0) ...opening.widgets];

    var y = bodyTop + _bodyPad;
    for (final i in page) {
      widgets.addAll(_rowWidgets(rows[i], y, fonts));
      y += rows[i].height;
    }
    final bodyBottom = last
        ? math.max(y, math.min(bodyTop + _minBody, lastBottom))
        : y;
    // Place libre sous la dernière ligne : barrée, pour que rien n'y soit
    // ajouté après coup.
    if (last && settings.strikeEmptyRows && bodyBottom - y > 2 * _size) {
      widgets.add(_strike(y, bodyBottom - 6));
    }
    widgets.addAll(_gridWidgets(tableTop, bodyTop, bodyBottom, fonts));

    if (last) {
      var top = bodyBottom;
      for (final s in sums) {
        widgets.addAll(_sumWidgets(s, top, fonts));
        top += _sumHeight;
      }
      for (final n in notes) {
        widgets.addAll(n.widgets(top, fonts));
        top += n.height;
      }
      widgets
        ..addAll(buildSignOff(org, settings.signOffLabel, fonts, images, top))
        ..addAll(footer.widgets);
    }
    if (pages.length > 1) {
      widgets.add(
        textRight(
          'Page ${p + 1}/${pages.length}',
          pageRight,
          pageHeight - 30,
          fonts.italic,
          9,
        ),
      );
    }
    if (draft) widgets.add(buildDraftWatermark(fonts));

    pdf.addPage(
      pw.Page(
        pageFormat: const PdfPageFormat(pageWidth, pageHeight),
        margin: pw.EdgeInsets.zero,
        build: (_) => pw.Stack(children: widgets),
      ),
    );
  }
  return pdf.save();
}

/// Haut de la première page : en-tête, date, titre et client. `bottom` : haut
/// du tableau.
({List<pw.Widget> widgets, double bottom}) _buildOpening(
  Document doc,
  Organization org,
  PdfFonts fonts,
  PdfImages images,
) {
  final header = buildHeader(org, fonts, images.logo);
  final widgets = [...header.widgets];
  var y = header.bottom + 5;

  final day = _date(doc.dateMs);
  final city = org.city.trim();
  final date = city.isEmpty ? 'Le $day' : '$city, le $day';
  widgets.add(textRight(date, pageRight, y, fonts.regular, _size));

  // Titre sur la ligne de la date, comme sur le modèle, s'il y tient ; sinon
  // dessous, sur toute la largeur.
  final number = ' N° ${doc.number}';
  double width(double k) =>
      fonts.bold.width(doc.type.label, 18 * k) +
      fonts.regular.width(number, 13 * k);
  const modelCenter = 265.0;
  final dateLeft = pageRight - fonts.regular.width(date, _size);
  final beside = modelCenter + width(1) / 2 < dateLeft - 12;
  final k = math.min(1.0, (pageRight - pageLeft) / width(1));
  y += beside ? 2 : 18;
  final left = (beside ? modelCenter : pageWidth / 2) - width(k) / 2;
  final labelWidth = fonts.bold.width(doc.type.label, 18 * k);
  widgets
    ..add(textAt(doc.type.label, left, y, fonts.bold, 18 * k))
    ..add(
      textAt(number, left + labelWidth, y + 4.6 * k, fonts.regular, 13 * k),
    );
  y += 30;

  const label = 'Organisation, Monsieur, Madame :';
  final clientLeft = pageLeft + fonts.bold.width(label, _size) + 8;
  final client = fitLines(
    doc.clientName,
    fonts.bold,
    size: _size,
    minSize: 8,
    maxWidth: pageRight - clientLeft,
    maxLines: 2,
  );
  widgets.add(textAt(label, pageLeft, y, fonts.bold, _size));
  for (final (i, line) in client.lines.indexed) {
    widgets.add(textAt(line, clientLeft, y + i * 13, fonts.bold, client.size));
  }
  y += client.lines.length * 13 + 2;
  for (var x = clientLeft; x < pageRight - 3; x += 6) {
    widgets.add(boxAt(x, y, 3.5, 0.6));
  }
  return (widgets: widgets, bottom: y + 14);
}

/// Texte centré dans la colonne [c] du tableau.
pw.Widget _cell(String text, int c, double top, PdfFace face) => textCenter(
  text,
  (_cols[c] + _cols[c + 1]) / 2,
  top,
  face,
  _size,
  maxWidth: _cols[c + 1] - _cols[c] - _cellPad,
);

List<pw.Widget> _rowWidgets(_Row row, double top, PdfFonts fonts) => [
  _cell(row.qty, 0, top, fonts.regular),
  for (final (i, line) in row.text.lines.indexed)
    textAt(
      line,
      _cols[1] + _cellPad,
      top + i * row.lineHeight,
      fonts.italic,
      row.text.size,
    ),
  _cell(row.unitPrice, 2, top, fonts.regular),
  _cell(row.total, 3, top, fonts.regular),
];

/// Titres de colonnes et filets.
List<pw.Widget> _gridWidgets(
  double top,
  double bodyTop,
  double bodyBottom,
  PdfFonts fonts,
) => [
  for (final (i, title) in const ['Qté', 'Désignation', 'P.U', 'P.T'].indexed)
    textAt(title, _cols[i] + _cellPad, top + 1.2, fonts.bold, _size),
  for (final y in [top, bodyTop, bodyBottom])
    boxAt(_cols.first, y, _cols.last - _cols.first + 0.7, 0.7),
  for (final x in _cols) boxAt(x, top, 0.7, bodyBottom - top),
];

/// Une ligne sous le corps ; Qté et Désignation y sont réunies.
List<pw.Widget> _sumWidgets(
  ({String label, String value, bool bold}) sum,
  double top,
  PdfFonts fonts,
) {
  final face = sum.bold ? fonts.bold : fonts.regular;
  return [
    textAt(sum.label, _cols[0] + _cellPad, top + 2.5, face, _size),
    _cell(sum.value, 3, top + 2.5, face),
    for (final c in const [0, 2, 3, 4]) boxAt(_cols[c], top, 0.7, _sumHeight),
    boxAt(_cols.first, top + _sumHeight, _cols.last - _cols.first + 0.7, 0.7),
  ];
}

/// Trait de clôture, du bas à gauche au haut à droite de la zone libre.
pw.Widget _strike(double top, double bottom) {
  final width = _cols.last - _cols.first - 2 * _cellPad;
  return pw.Positioned(
    left: _cols.first + _cellPad,
    top: top,
    child: pw.CustomPaint(
      size: PdfPoint(width, bottom - top),
      painter: (canvas, size) => canvas
        ..setStrokeColor(PdfColors.black)
        ..setLineWidth(0.8)
        ..drawLine(0, 0, size.x, size.y)
        ..strokePath(),
    ),
  );
}
