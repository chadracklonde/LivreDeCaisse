import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../domain/money.dart';
import '../domain/organization.dart';
import '../domain/receipt.dart';
import 'doc_table.dart' show pdfDate;
import 'fonts.dart';
import 'letterhead.dart';
import 'qr_box.dart';
import 'seal_choice.dart';

// Reçu de la radio, relevé sur assets/source/modele_recu.pdf (A4). Points,
// origine en haut à gauche.

const _provisionalNote =
    'Reçu non confirmé par le serveur : à remplacer par le reçu définitif.';

/// Cadre de la signature, et jour du reçu au-dessus.
const _frameLeft = 214.0, _frameWidth = 246.0, _frameHeight = 132.0;
const _dateHeight = 26.0;

/// Ordonnée du jour quand les textes sont courts, comme sur le modèle.
const _dateTop = 458.0;

/// Bas du cadre de la signature sur le modèle : le pied de page reste dessous.
const _modelBottom = _dateTop + _dateHeight + _frameHeight;

/// Écart au moins entre ce cadre et le pied de page.
const _footerSpace = 8.0;

/// Réductions essayées, dans l'ordre, pour des textes très longs.
const _scales = [1.0, 0.9, 0.8, 0.7, 0.6, 0.5];

/// `Recu-0150-DR-RTC-MALI-2026.pdf` : le numéro, réduit à ses lettres et
/// chiffres.
String receiptFileName(Receipt r) {
  final words = RegExp(
    r'[\p{L}\p{N}]+',
    unicode: true,
  ).allMatches(r.number).map((m) => m.group(0)!);
  return '${['Recu', ...words].join('-')}.pdf';
}

/// Marques à poser en travers du reçu. Un reçu annulé n'est jamais provisoire :
/// aucun reçu définitif ne le remplacera.
List<String> receiptWatermarks(Receipt r, QrState qr) {
  if (!r.isActive) return const ['ANNULÉ'];
  return qr == QrState.unconfirmed ? const ['PROVISOIRE'] : const [];
}

/// Montant de l'encadré : « 180,00 $ ». Ses espaces ne se coupent pas et sont
/// dans les polices embarquées.
String _amount(Receipt r) =>
    formatMoney(r.amountCents, r.currency).replaceAll(RegExp(r'\s'), '\u00A0');

/// Ligne de points à compléter.
pw.Widget _dots(double left, double top) => pw.Positioned(
  left: left,
  top: top,
  child: pw.CustomPaint(
    size: PdfPoint(pageRight - left, 1.2),
    painter: (canvas, size) => canvas
      ..setStrokeColor(PdfColors.black)
      ..setLineWidth(1)
      ..setLineCap(PdfLineCap.round)
      ..setLineDashPattern(const [0, 3.6])
      ..drawLine(0, size.y / 2, size.x, size.y / 2)
      ..strokePath(),
  ),
);

pw.Widget _frame(
  double left,
  double top,
  double width,
  double height,
  PdfColor color,
) => pw.Positioned(
  left: left,
  top: top,
  child: pw.Container(
    width: width,
    height: height,
    decoration: pw.BoxDecoration(
      border: pw.Border.all(color: color, width: 0.8),
    ),
  ),
);

/// Signature et cachet dans leur cadre. La signature est celle du dernier
/// signataire du profil, le Directeur.
List<pw.Widget> _signature(
  Organization org,
  PdfFonts fonts,
  PdfImages images,
  double top,
) {
  final signer = org.signatories.length - 1;
  final signature = signer >= 0 && signer < images.signatures.length
      ? images.signatures[signer]
      : null;
  pw.Widget image(
    pw.ImageProvider i,
    double dx,
    double dy,
    double w,
    double h,
  ) => pw.Positioned(
    left: _frameLeft + dx,
    top: top + dy,
    child: pw.Image(i, width: w, height: h, fit: pw.BoxFit.contain),
  );
  return [
    _frame(_frameLeft, top, _frameWidth, _frameHeight, PdfColors.grey400),
    if (images.stamp case final stamp?) image(stamp, 24, 38, 150, 88),
    if (signature != null) image(signature, 92, 16, 146, 84),
    textAt('Signature', _frameLeft + 14, top + 10, fonts.regular, 13),
  ];
}

/// Corps du reçu, sous l'en-tête. [k] réduit les textes et leurs écarts, jamais
/// le cadre ni le code QR.
({List<pw.Widget> widgets, double bottom}) _body(
  Receipt r,
  Organization org,
  PdfFonts fonts,
  PdfImages images,
  QrState qr,
  double top,
  double k,
) {
  const width = pageRight - pageLeft;
  final widgets = <pw.Widget>[];

  // Montant encadré, en haut à droite.
  const boxHeight = 46.0, maxBox = 320.0;
  final amount = _amount(r);
  final amountSize = fitSize(amount, fonts.boldItalic, 32, maxBox - 28);
  final boxWidth = math.max(
    184.0,
    fonts.boldItalic.width(amount, amountSize) + 28,
  );
  var y = top + 12;
  widgets
    ..add(_frame(pageRight - boxWidth, y, boxWidth, boxHeight, PdfColors.black))
    ..add(
      textCenter(
        amount,
        pageRight - boxWidth / 2,
        y + (boxHeight - amountSize * 1.15) / 2,
        fonts.boldItalic,
        amountSize,
      ),
    );
  y += boxHeight + 16 * k;

  // Titre souligné.
  final title = 'REÇU N° ${r.number}';
  final titleSize = fitSize(title, fonts.bold, 15 * k, width);
  final titleWidth = fonts.bold.width(title, titleSize);
  widgets
    ..add(textCenter(title, pageWidth / 2, y, fonts.bold, titleSize))
    ..add(
      boxAt(
        (pageWidth - titleWidth) / 2,
        y + titleSize * 1.17,
        titleWidth,
        1.1,
      ),
    );
  y += 23 * k;
  if (receiptWatermarks(r, qr).contains('PROVISOIRE')) {
    widgets.add(
      textCenter(_provisionalNote, pageWidth / 2, y, fonts.bold, 10.5),
    );
  }
  y += 26 * k;

  // « Libellé : texte », sur au moins [rows] lignes pointillées ; un texte trop
  // long est d'abord réduit, puis passe à la ligne. Sans [hint] sous le libellé,
  // les lignes suivantes partent du bord, comme sur le modèle.
  void field(String label, String text, {int rows = 1, String hint = ''}) {
    final labelSize = 14 * k;
    final left = pageLeft + fonts.regular.width('$label ', labelSize) + 3;
    final fit = fitLines(
      text,
      fonts.italic,
      size: 13 * k,
      minSize: 10 * k,
      maxWidth: pageRight - left - 3,
      maxLines: rows,
    );
    final count = math.max(rows, fit.lines.length);
    final step = (count > rows ? 17 : 26) * k;
    widgets.add(textAt(label, pageLeft, y, fonts.regular, labelSize));
    if (hint.isNotEmpty) {
      widgets.add(
        textAt(hint, pageLeft, y + labelSize * 1.25, fonts.regular, 9 * k),
      );
    }
    for (var i = 0; i < count; i++) {
      if (i < fit.lines.length) {
        widgets.add(
          textAt(
            fit.lines[i],
            left + 3,
            y + (labelSize - fit.size) * 0.9 - 1.5 * k,
            fonts.italic,
            fit.size,
          ),
        );
      }
      widgets.add(
        _dots(
          i > 0 && hint.isEmpty ? pageLeft : left,
          y + labelSize * 0.9 + 3 * k,
        ),
      );
      y += step;
    }
    y += 15 * k;
  }

  field('Reçu de :', r.payer);
  field('La somme de :', r.amountWords, hint: '(En toutes lettres)');
  field('Pour :', r.purpose, rows: 2);

  final day = pdfDate(r.sourceDateMs);
  for (final line in [
    switch (r.sourceKind) {
      ReceiptSource.payment => 'Facture n° ${r.docNumber} — paiement du $day',
      ReceiptSource.entry => 'Entrée de caisse du $day',
    },
    if (r.collectedAsInterim) 'Encaissé par ${r.collectedByName} (intérim)',
    if (r.createdAsInterim) 'Reçu établi par ${r.createdByName} (intérim)',
  ]) {
    final size = 9.5 * k;
    for (final part in wrapText(line, fonts.regular, size, width)) {
      widgets.add(textAt(part, pageLeft, y, fonts.regular, size));
      y += size * 1.35;
    }
  }

  y = math.max(y + 12 * k, _dateTop);
  final city = org.city.trim(), date = pdfDate(r.dateMs);
  widgets.add(
    textCenter(
      city.isEmpty ? 'Le $date' : '$city, le $date',
      _frameLeft + _frameWidth / 2,
      y,
      fonts.regular,
      14,
      maxWidth: _frameWidth,
    ),
  );
  y += _dateHeight;
  widgets.addAll(_signature(org, fonts, images, y));
  final bottom = y + _frameHeight;
  if (qr == QrState.shown) {
    final box = qrBoxSize();
    widgets.addAll(
      buildQrBox(
        fonts,
        r.id,
        // Le code, sans sa marge blanche, s'aligne sur les textes.
        left: pageLeft - (box.width - qrSize) / 2,
        top: bottom - box.height,
        legend: 'Vérifier ce reçu',
      ),
    );
  }
  return (widgets: widgets, bottom: bottom);
}

/// Tout ce qui se pose sur la page du reçu, et le bas du corps (au-dessus du
/// pied de page).
@visibleForTesting
({List<pw.Widget> widgets, double bottom}) receiptLayout({
  required Receipt receipt,
  required Organization org,
  required PdfFonts fonts,
  required PdfImages images,
  required QrState qr,
}) {
  final header = buildHeader(org, fonts, images.logo);
  final footer = buildFooter(org, fonts, minTop: _modelBottom + _footerSpace);
  late ({List<pw.Widget> widgets, double bottom}) body;
  for (final k in _scales) {
    body = _body(receipt, org, fonts, images, qr, header.bottom, k);
    if (body.bottom <= footer.top - _footerSpace) break;
  }
  return (
    widgets: [
      // Sous le reste : le code QR doit rester net.
      for (final mark in receiptWatermarks(receipt, qr))
        buildWatermark(fonts, mark),
      ...header.widgets,
      ...body.widgets,
      ...footer.widgets,
    ],
    bottom: body.bottom,
  );
}

/// PDF A4 d'un reçu, fabriqué sur l'appareil, toujours sur une page.
///
/// [qr] : le code n'est dessiné que s'il est [QrState.shown]. Non confirmé, le
/// reçu sort « PROVISOIRE ». [seals] : cachet et signature à dessiner, jamais
/// sur un reçu provisoire ni annulé.
Future<Uint8List> buildReceiptPdf({
  required Receipt receipt,
  required Organization org,
  required Branding branding,
  required QrState qr,
  SealChoice seals = SealChoice.none,
}) async {
  final fonts = await loadPdfFonts();
  final images = await loadPdfImages(
    branding,
    seals: receipt.isActive && qr != QrState.unconfirmed
        ? seals
        : SealChoice.none,
  );
  final layout = receiptLayout(
    receipt: receipt,
    org: org,
    fonts: fonts,
    images: images,
    qr: qr,
  );
  final pdf =
      pw.Document(
        title: 'Reçu ${receipt.number}',
        author: org.legalName,
        creator: 'Livre de Caisse',
      )..addPage(
        pw.Page(
          pageFormat: const PdfPageFormat(pageWidth, pageHeight),
          margin: pw.EdgeInsets.zero,
          build: (_) => pw.Stack(children: layout.widgets),
        ),
      );
  return pdf.save();
}
