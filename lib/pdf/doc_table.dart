import 'dart:math' as math;
import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../domain/doc_settings.dart';
import '../domain/document.dart';
import '../domain/money.dart';
import '../domain/organization.dart';
import 'fonts.dart';
import 'letterhead.dart';
import 'paginate.dart';
import 'qr_box.dart';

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
String pdfDate(int ms) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(d.day)}/${two(d.month)}/${d.year}';
}

/// Filets verticaux du tableau : Qté, Désignation, P.U, P.T.
const tableCols = [pageLeft, 103.0, 300.0, 419.0, pageRight];
const tableTextSize = 10.5;
const tableCellPad = 6.0;
const _headHeight = 14.5;
const _bodyPad = 8.0;

/// Espace sous le texte d'une ligne du tableau.
const tableRowGap = 8.0;
const _sumHeight = 17.0;

/// Corps du tableau quand il a de la place : 8 lignes de 36 points, la hauteur
/// du cadre sur le modèle.
const _minBody = 8 * 36.0;

const _noteSize = 9.5;

/// Haut du tableau à partir de la deuxième page, et bas de page.
const _nextTableTop = 40.0;
const _openBottom = pageHeight - 45;

/// Un morceau du tableau qui ne se coupe pas entre deux pages : une ligne, ou
/// une ligne et l'intitulé ou le sous-total qui l'accompagne.
class TableBlock {
  const TableBlock(this.height, this.paint);

  final double height;

  /// Éléments du bloc, son haut à l'ordonnée donnée.
  final List<pw.Widget> Function(double top) paint;
}

/// Une ligne sous le corps du tableau (total, remise, acompte…).
typedef TableSum = ({String label, String value, bool bold});

/// Texte sous le tableau (montant en lettres, validité, mention libre).
class PdfNote {
  PdfNote(String text, PdfFonts fonts)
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

/// Conditions de l'offre, une par texte ; une condition vide n'écrit pas son
/// intitulé. Elles se lisent aussi sur la page publique du document : le papier
/// les porte donc toujours.
List<PdfNote> conditionNotes(Document doc, PdfFonts fonts) => [
  for (final (label, text) in [
    ('Acompte', doc.deposit),
    ("Délai d'exécution", doc.delay),
    ('Garantie', doc.warranty),
  ])
    if (text.trim().isNotEmpty) PdfNote('$label : ${text.trim()}', fonts),
];

/// Espace entre le code QR et ce qui l'entoure.
const _qrGap = 2.0;

/// Coin du code QR d'un document : en bas à gauche de la dernière page, posé
/// sur le pied de page de [org], ses traits à l'aplomb du tableau.
({double left, double top}) documentQrCorner(Organization org, PdfFonts fonts) {
  final box = qrBoxSize();
  return (
    left: pageLeft - (box.width - qrSize) / 2,
    top: buildFooter(org, fonts).top - _qrGap - box.height,
  );
}

/// Texte centré dans la colonne [c] du tableau.
pw.Widget tableCell(String text, int c, double top, PdfFace face) => textCenter(
  text,
  (tableCols[c] + tableCols[c + 1]) / 2,
  top,
  face,
  tableTextSize,
  maxWidth: tableCols[c + 1] - tableCols[c] - tableCellPad,
);

/// Largeur de la colonne Désignation, marges comprises.
double get designationWidth => tableCols[2] - tableCols[1] - 2 * tableCellPad;

/// Haut de la première page : en-tête, date, titre et client. `bottom` : haut
/// du tableau.
///
/// [title] est le titre en grand ; [number], s'il y en a un, le suit en plus
/// petit (« N° … »). Un client vide n'imprime pas la ligne du client. [extras]
/// est posé entre le client et le tableau.
({List<pw.Widget> widgets, double bottom}) buildOpening({
  required Document doc,
  required Organization org,
  required PdfFonts fonts,
  required PdfImages images,
  required String title,
  String? number,
  List<OpeningExtra> extras = const [],
}) {
  final header = buildHeader(org, fonts, images.logo);
  final widgets = [...header.widgets];
  var y = header.bottom + 5;

  final day = pdfDate(doc.dateMs);
  final city = org.city.trim();
  final date = city.isEmpty ? 'Le $day' : '$city, le $day';
  widgets.add(textRight(date, pageRight, y, fonts.regular, tableTextSize));

  // Titre sur la ligne de la date, comme sur le modèle, s'il y tient ; sinon
  // dessous, sur toute la largeur.
  final numberText = number == null ? '' : ' N° $number';
  double width(double k) =>
      fonts.bold.width(title, 18 * k) + fonts.regular.width(numberText, 13 * k);
  const modelCenter = 265.0;
  final dateLeft = pageRight - fonts.regular.width(date, tableTextSize);
  final beside = modelCenter + width(1) / 2 < dateLeft - 12;
  final k = math.min(1.0, (pageRight - pageLeft) / width(1));
  if (!beside && k < 0.7) {
    // Titre libre très long : sur plusieurs lignes, le numéro dessous.
    final lines = wrapText(title, fonts.bold, 16, pageRight - pageLeft);
    y += 18;
    for (final (i, l) in lines.take(3).indexed) {
      widgets.add(textCenter(l, pageWidth / 2, y + i * 20, fonts.bold, 16));
    }
    y += math.min(3, lines.length) * 20;
    if (numberText.isNotEmpty) {
      widgets.add(
        textCenter(
          numberText.trim(),
          pageWidth / 2,
          y + 2,
          fonts.regular,
          13,
          maxWidth: pageRight - pageLeft,
        ),
      );
      y += 18;
    }
    y += 12;
  } else {
    y += beside ? 2 : 18;
    final left = (beside ? modelCenter : pageWidth / 2) - width(k) / 2;
    final labelWidth = fonts.bold.width(title, 18 * k);
    widgets.add(textAt(title, left, y, fonts.bold, 18 * k));
    if (numberText.isNotEmpty) {
      widgets.add(
        textAt(
          numberText,
          left + labelWidth,
          y + 4.6 * k,
          fonts.regular,
          13 * k,
        ),
      );
    }
    y += 30;
  }

  var bottom = y;
  if (doc.type != DocType.quote || doc.clientName.trim().isNotEmpty) {
    const label = 'Organisation, Monsieur, Madame :';
    final clientLeft = pageLeft + fonts.bold.width(label, tableTextSize) + 8;
    final client = fitLines(
      doc.clientName,
      fonts.bold,
      size: tableTextSize,
      minSize: 8,
      maxWidth: pageRight - clientLeft,
      maxLines: 2,
    );
    widgets.add(textAt(label, pageLeft, y, fonts.bold, tableTextSize));
    for (final (i, line) in client.lines.indexed) {
      widgets.add(
        textAt(line, clientLeft, y + i * 13, fonts.bold, client.size),
      );
    }
    y += client.lines.length * 13 + 2;
    for (var x = clientLeft; x < pageRight - 3; x += 6) {
      widgets.add(boxAt(x, y, 3.5, 0.6));
    }
    bottom = y + 14;
  }

  for (final extra in extras) {
    final built = extra.build(fonts, bottom + 2);
    widgets.addAll(built.widgets);
    bottom += built.height + 2;
  }
  return (widgets: widgets, bottom: bottom);
}

/// Texte posé sous le client : objet, phrase d'introduction.
class OpeningExtra {
  const OpeningExtra({this.label, required this.text, this.italic = false});

  /// Mot en gras devant le texte (« Objet : »).
  final String? label;
  final String text;
  final bool italic;

  ({List<pw.Widget> widgets, double height}) build(PdfFonts fonts, double top) {
    final labelWidth = label == null
        ? 0.0
        : fonts.bold.width(label!, tableTextSize) + 6;
    final face = italic ? fonts.italic : fonts.regular;
    final fit = fitLines(
      text,
      face,
      size: tableTextSize,
      minSize: 8,
      maxWidth: pageRight - pageLeft - labelWidth,
      maxLines: 8,
    );
    final line = fit.size * 1.25;
    return (
      widgets: [
        if (label != null)
          textAt(label!, pageLeft, top, fonts.bold, tableTextSize),
        for (final (i, l) in fit.lines.indexed)
          textAt(l, pageLeft + labelWidth, top + i * line, face, fit.size),
      ],
      height: fit.lines.length * line + 4,
    );
  }
}

/// Titres de colonnes et filets.
List<pw.Widget> _gridWidgets(
  double top,
  double bodyTop,
  double bodyBottom,
  PdfFonts fonts,
) => [
  for (final (i, title) in const ['Qté', 'Désignation', 'P.U', 'P.T'].indexed)
    textAt(
      title,
      tableCols[i] + tableCellPad,
      top + 1.2,
      fonts.bold,
      tableTextSize,
    ),
  for (final y in [top, bodyTop, bodyBottom])
    boxAt(tableCols.first, y, tableCols.last - tableCols.first + 0.7, 0.7),
  for (final x in tableCols) boxAt(x, top, 0.7, bodyBottom - top),
];

/// Une ligne sous le corps ; Qté et Désignation y sont réunies.
List<pw.Widget> _sumWidgets(TableSum sum, double top, PdfFonts fonts) {
  final face = sum.bold ? fonts.bold : fonts.regular;
  return [
    textAt(
      sum.label,
      tableCols[0] + tableCellPad,
      top + 2.5,
      face,
      tableTextSize,
    ),
    tableCell(sum.value, 3, top + 2.5, face),
    for (final c in const [0, 2, 3, 4])
      boxAt(tableCols[c], top, 0.7, _sumHeight),
    boxAt(
      tableCols.first,
      top + _sumHeight,
      tableCols.last - tableCols.first + 0.7,
      0.7,
    ),
  ];
}

/// Trait de clôture, du bas à gauche au haut à droite de la zone libre.
pw.Widget _strike(double top, double bottom) {
  final width = tableCols.last - tableCols.first - 2 * tableCellPad;
  return pw.Positioned(
    left: tableCols.first + tableCellPad,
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

/// Pose le tableau sur les pages A4 : en-tête de la première page, titres de
/// colonnes répétés, total, textes, signataires et pied de page sur la
/// dernière, « Page n/N » en bas de chacune, marque en travers si [doc] est un
/// brouillon ou annulé.
///
/// [qr] : le code de la page publique n'est dessiné, en bas à gauche de la
/// dernière page, que s'il est à montrer et que ce n'est pas un brouillon. Sa
/// place n'est prise qu'alors.
Future<Uint8List> renderTablePdf({
  required Document doc,
  required Organization org,
  required DocSettings settings,
  required PdfFonts fonts,
  required PdfImages images,
  required ({List<pw.Widget> widgets, double bottom}) opening,
  required List<TableBlock> blocks,
  required List<TableSum> sums,
  required List<PdfNote> notes,
  required bool draft,
  QrState qr = QrState.unconfirmed,
}) async {
  final footer = buildFooter(org, fonts);
  final corner = qr == QrState.shown && !isDraftPdf(doc, draft: draft)
      ? documentQrCorner(org, fonts)
      : null;
  final marks = watermarkLabels(doc, draft: draft);

  // Bas du corps du tableau quand le total, les textes, les signatures et le
  // pied de page suivent.
  final lastBottom =
      (corner == null ? footer.top - 8 : corner.top - _qrGap) -
      signOffHeight -
      notes.fold(0.0, (h, n) => h + n.height) -
      sums.length * _sumHeight;
  final firstBody = opening.bottom + _headHeight;
  const nextBody = _nextTableTop + _headHeight;
  final pages = paginateRows(
    [for (final b in blocks) b.height],
    PageCaps(
      firstLast: lastBottom - firstBody - _bodyPad,
      firstNonLast: _openBottom - firstBody - _bodyPad,
      otherLast: lastBottom - nextBody - _bodyPad,
      otherNonLast: _openBottom - nextBody - _bodyPad,
    ),
    splitTotal: corner != null || conditionNotes(doc, fonts).isNotEmpty,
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
      widgets.addAll(blocks[i].paint(y));
      y += blocks[i].height;
    }
    // Page sans ligne : le total seul, sans cadre vide au-dessus.
    final bodyBottom = page.isEmpty && p > 0
        ? bodyTop
        : last
        ? math.max(y, math.min(bodyTop + _minBody, lastBottom))
        : y;
    // Place libre sous la dernière ligne : barrée, pour que rien n'y soit
    // ajouté après coup.
    if (last &&
        settings.strikeEmptyRows &&
        bodyBottom - y > 2 * tableTextSize) {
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
    widgets.add(
      textRight(
        'Page ${p + 1}/${pages.length}',
        pageRight,
        pageHeight - 30,
        fonts.italic,
        9,
      ),
    );
    for (final mark in marks) {
      widgets.add(buildWatermark(fonts, mark));
    }
    // Par-dessus la marque : un document annulé garde un code lisible.
    if (corner != null && last) {
      widgets.addAll(
        buildQrBox(fonts, doc.id, left: corner.left, top: corner.top),
      );
    }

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
