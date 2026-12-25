import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:image/image.dart' as img;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../domain/document.dart';
import '../domain/organization.dart';
import 'fonts.dart';
import 'seal_choice.dart';

// Papier à en-tête de la radio, relevé sur assets/source/modele_facture.pdf
// (Letter) et ramené à l'A4. Points, origine en haut à gauche.

const pageWidth = 595.28;
const pageHeight = 841.89;

/// Bords gauche et droit du tableau et des textes.
const pageLeft = 57.0;
const pageRight = 538.0;

/// Images prêtes à dessiner.
class PdfImages {
  const PdfImages({required this.logo, this.stamp, this.signatures = const []});

  final pw.ImageProvider logo;
  final pw.ImageProvider? stamp;
  final List<pw.ImageProvider?> signatures;
}

/// Plus grand côté des images embarquées, en pixels : environ 300 points par
/// pouce à l'impression, sans alourdir le PDF.
const _logoSide = 400, _sealSide = 600;

/// `null` si l'image est illisible.
pw.ImageProvider? _decode(Uint8List bytes, int maxSide) {
  try {
    final decoded = img.decodeImage(bytes);
    if (decoded == null) return null;
    if (math.max(decoded.width, decoded.height) <= maxSide) {
      return pw.MemoryImage(bytes);
    }
    final wide = decoded.width >= decoded.height;
    return pw.MemoryImage(
      img.encodePng(
        img.copyResize(
          decoded,
          width: wide ? maxSide : null,
          height: wide ? null : maxSide,
          interpolation: img.Interpolation.average,
        ),
      ),
    );
  } on Object {
    // Une image abîmée ne doit pas empêcher de sortir la facture.
    return null;
  }
}

pw.ImageProvider? _bundledLogo;

/// Logo du profil ou, à défaut (absent ou illisible), celui de l'application,
/// comme `BrandLogo`. Une image que [seals] ne demande pas n'est pas décodée.
Future<PdfImages> loadPdfImages(
  Branding branding, {
  required SealChoice seals,
}) async {
  final custom = branding.logo;
  var logo = custom == null ? null : _decode(custom, _logoSide);
  logo ??= _bundledLogo ??= _decode(
    (await rootBundle.load('assets/brand/logo.png')).buffer.asUint8List(),
    _logoSide,
  )!;
  final stamp = seals.stamp ? branding.stamp : null;
  return PdfImages(
    logo: logo,
    stamp: stamp == null ? null : _decode(stamp, _sealSide),
    signatures: [
      if (seals.signatures)
        for (final s in branding.signatures)
          s == null ? null : _decode(s, _sealSide),
    ],
  );
}

pw.Widget _image(
  pw.ImageProvider image,
  double left,
  double top,
  double width,
  double height,
) => pw.Positioned(
  left: left,
  top: top,
  child: pw.Image(image, width: width, height: height, fit: pw.BoxFit.contain),
);

/// Double filet du modèle : un trait fin au-dessus d'un trait deux fois plus
/// épais, séparés par un blanc de l'épaisseur du premier.
List<pw.Widget> _doubleRule(double top) => [
  boxAt(pageLeft - 1, top, pageRight - pageLeft + 2, 1.3),
  boxAt(pageLeft - 1, top + 2.6, pageRight - pageLeft + 2, 2.6),
];

/// « Maniema » → « PROVINCE DU MANIEMA ».
String _provinceLine(String province) {
  final p = province.trim();
  if (p.toLowerCase().startsWith('province')) return p.toUpperCase();
  final elided = RegExp('^[aeiouyéèêh]', caseSensitive: false).hasMatch(p);
  return "PROVINCE ${elided ? "DE L'" : 'DU '}$p".toUpperCase();
}

/// En-tête : logo à gauche, identité de la radio centrée, double filet.
/// `bottom` : ordonnée sous le filet.
({List<pw.Widget> widgets, double bottom}) buildHeader(
  Organization org,
  PdfFonts fonts,
  pw.ImageProvider logo,
) {
  const center = 315.0;
  const maxWidth = 2 * (pageRight - center);
  final widgets = <pw.Widget>[_image(logo, 41, 16, 95, 95)];
  var y = 24.0;
  void add(String text, PdfFace face, double size, double advance) {
    if (text.trim().isEmpty) return;
    widgets.add(
      textCenter(text.trim(), center, y, face, size, maxWidth: maxWidth),
    );
    y += advance;
  }

  add(org.country.toUpperCase(), fonts.regular, 11, 12.7);
  if (org.province.trim().isNotEmpty) {
    add(_provinceLine(org.province), fonts.regular, 11, 12.7);
  }
  add(
    [
      for (final s in [org.city, org.province])
        if (s.trim().isNotEmpty) s.trim().toUpperCase(),
    ].join('/'),
    fonts.regular,
    11,
    12.7,
  );

  // « Radio … « RTC-MALI » asbl » : le nom, puis le sigle en grand et la forme
  // juridique en petit.
  final split = RegExp(r'^(.*?)\s*(«[^»]*»|"[^"]*"|“[^”]*”)\s*(.*)$')
      .firstMatch(org.legalName.trim());
  if (split == null) {
    add(org.legalName.toUpperCase(), fonts.bold, 11, 14);
  } else {
    add(split.group(1)!.toUpperCase(), fonts.bold, 11, 13);
    final sigle = split.group(2)!, form = split.group(3)!;
    final tail = form.isEmpty ? '' : ' $form';
    final sigleWidth = fonts.bold.width(sigle, 17);
    final left = center - (sigleWidth + fonts.bold.width(tail, 9)) / 2;
    widgets.add(textAt(sigle, left, y, fonts.bold, 17));
    if (form.isNotEmpty) {
      widgets.add(textAt(tail, left + sigleWidth, y + 7.4, fonts.bold, 9));
    }
    y += 19.5;
  }
  if (org.frequency.trim().isNotEmpty) {
    add('Fréquence : ${org.frequency.trim()}', fonts.bold, 10.5, 13);
  }
  add(org.slogan, fonts.italic, 9.5, 12);
  add(
    [
      if (org.rccm.trim().isNotEmpty) 'RCCM : ${org.rccm.trim()}',
      if (org.idNat.trim().isNotEmpty) 'Id. Nat. : ${org.idNat.trim()}',
      if (org.taxId.trim().isNotEmpty) 'N° Impôt : ${org.taxId.trim()}',
    ].join('  |  '),
    fonts.regular,
    8.5,
    11,
  );

  final rule = math.max(119.0, y + 4);
  widgets.addAll(_doubleRule(rule));
  return (widgets: widgets, bottom: rule + 5);
}

const _footerSize = 9.5;

/// Taille en dessous de laquelle le pied de page n'est plus réduit, mais coupé.
const _footerMinSize = 6.0;
const _footerLine = 12.0;
const _footerBottom = pageHeight - 40;

/// Du haut du filet au premier texte.
const _footerGap = 7.0;

/// Largeur au plus du siège, à gauche, et des contacts, à droite.
const _seatWidth = 180.0, _contactWidth = 290.0;

/// Bleu des liens du modèle.
const _linkColor = PdfColor.fromInt(0xff0000f5);

/// [lines] réduites aux [count] premières ; la dernière finit alors par « … »
/// et tient dans [width].
List<String> _cut(
  List<String> lines,
  int count,
  PdfFace face,
  double size,
  double width,
) {
  if (lines.length <= count) return lines;
  if (count <= 0) return const [];
  final runes = lines[count - 1].runes.toList();
  String last() => '${String.fromCharCodes(runes).trimRight()}…';
  while (runes.isNotEmpty && face.width(last(), size) > width) {
    runes.removeLast();
  }
  return [...lines.take(count - 1), last()];
}

/// Pied de page, posé en bas : siège à gauche, contacts à droite. `top` :
/// ordonnée du filet.
///
/// [minTop] : `top` ne passe jamais au-dessus. Un pied trop haut est réduit
/// jusqu'à [_footerMinSize], puis coupé.
({List<pw.Widget> widgets, double top}) buildFooter(
  Organization org,
  PdfFonts fonts, {
  double minTop = 0,
}) {
  for (var size = _footerSize; ; size -= 0.5) {
    final last = size <= _footerMinSize;
    final footer = _footerAt(org, fonts, size, cutAt: last ? minTop : null);
    if (last || footer.top >= minTop) return footer;
  }
}

/// Le pied de page écrit en [size] points ; [cutAt] : ordonnée au-dessus de
/// laquelle ses lignes en trop sont retirées.
({List<pw.Widget> widgets, double top}) _footerAt(
  Organization org,
  PdfFonts fonts,
  double size, {
  double? cutAt,
}) {
  final face = fonts.regular;
  final lineHeight = _footerLine * size / _footerSize;
  final noteSize = math.max(_footerMinSize, 8.5 * size / _footerSize);
  final noteLine = 10.5 * noteSize / 8.5;
  List<String> wrap(String text, double width) =>
      text.trim().isEmpty ? const [] : wrapText(text, face, size, width);

  final indent = face.width('Siège : ', size);
  var address = wrap(org.address, _seatWidth - indent);
  final linkPattern = RegExp(r'@|^www\.|^https?://');
  const labels = {'Contact', 'E-mail', ':', '–'};
  final reach = [
    if (org.postalBox.trim().isNotEmpty)
      (text: 'Poste : ${org.postalBox.trim()}', links: false),
    if (org.phones.isNotEmpty)
      (text: 'Tél : ${org.phones.join(' | ')}', links: false),
    if (org.emails.isNotEmpty)
      (text: 'E-mail : ${org.emails.join(' – ')}', links: true),
  ];
  // `links` : tout y est lien, sauf les intitulés et les tirets. Le nom du site
  // n'a pas toujours « www. », et une adresse très longue peut être coupée.
  var contacts = [
    for (final (i, c) in reach.indexed)
      for (final line in wrap(
        '${i == 0 ? 'Contact : ' : ''}${c.text}',
        _contactWidth,
      ))
        (text: line, links: c.links),
    for (final line in wrap(org.website, _contactWidth))
      (text: line, links: true),
  ];
  var note = org.footerNote.trim().isEmpty
      ? const <String>[]
      : wrapText(org.footerNote, fonts.italic, noteSize, pageRight - pageLeft);

  if (cutAt != null) {
    // La mention garde au plus la moitié de la place, ou ce que les deux blocs
    // laissent.
    final room = _footerBottom - _footerGap - cutAt;
    final rows = math.max(address.length, contacts.length);
    note = _cut(
      note,
      math.max(room / 2, room - rows * lineHeight) ~/ noteLine,
      fonts.italic,
      noteSize,
      pageRight - pageLeft,
    );
    final kept = (room - note.length * noteLine) ~/ lineHeight;
    address = _cut(address, kept, face, size, _seatWidth - indent);
    final shown = _cut(
      [for (final c in contacts) c.text],
      kept,
      face,
      size,
      _contactWidth,
    );
    contacts = [
      for (final (i, text) in shown.indexed)
        (text: text, links: contacts[i].links),
    ];
  }

  final rows = math.max(address.length, contacts.length);
  final top =
      _footerBottom - note.length * noteLine - rows * lineHeight - _footerGap;
  final widgets = _doubleRule(top);
  var y = top + _footerGap;
  for (final (i, line) in address.indexed) {
    if (i == 0) {
      widgets.add(textAt('Siège :', pageLeft, y, face, size));
    }
    widgets.add(
      textAt(line, pageLeft + indent, y + i * lineHeight, face, size),
    );
  }
  final space = face.width(' ', size);
  for (final (i, line) in contacts.indexed) {
    final top = y + i * lineHeight;
    var x = pageRight - face.width(line.text, size);
    for (final word in line.text.split(' ')) {
      final width = face.width(word, size);
      final link = line.links
          ? !labels.contains(word)
          : linkPattern.hasMatch(word);
      final color = link ? _linkColor : PdfColors.black;
      widgets.add(textAt(word, x, top, face, size, color: color));
      if (link) {
        // Juste sous la ligne de base.
        widgets.add(boxAt(x, top + size * 1.02, width, 0.6, color: color));
      }
      x += width + space;
    }
  }
  y += rows * lineHeight;
  for (final (i, line) in note.indexed) {
    widgets.add(
      textCenter(line, pageWidth / 2, y + i * noteLine, fonts.italic, noteSize),
    );
  }
  return (widgets: widgets, top: top);
}

/// Hauteur du bloc des signataires.
const signOffHeight = 132.0;

/// Largeur au plus d'un nom ou d'une fonction de signataire.
const _signerWidth = 156.0;

/// Mention, cachet, signatures, puis noms et fonctions. [top] : bas de ce qui
/// précède.
List<pw.Widget> buildSignOff(
  Organization org,
  String label,
  PdfFonts fonts,
  PdfImages images,
  double top,
) {
  // Comme sur le modèle : deux signataires à gauche et à droite, le cachet
  // entre les deux, contre le second.
  final centers = org.signatories.length == 1 ? [455.0] : [135.0, 455.0];
  final stamp = images.stamp;
  return [
    if (stamp != null) _image(stamp, 264, top + 42, 150, 88),
    for (final (i, s) in images.signatures.take(centers.length).indexed)
      if (s != null) _image(s, centers[i] - 80, top + 34, 160, 60),
    textCenter(
      label,
      pageWidth / 2,
      top + 22,
      fonts.bold,
      11,
      maxWidth: pageRight - pageLeft,
    ),
    for (final (i, s) in org.signatories.indexed) ...[
      textCenter(
        s.name,
        centers[i],
        top + 88,
        fonts.bold,
        11,
        maxWidth: _signerWidth,
      ),
      if (s.name.trim().isNotEmpty)
        boxAt(
          centers[i] - math.min(_signerWidth, fonts.bold.width(s.name, 11)) / 2,
          top + 100.5,
          math.min(_signerWidth, fonts.bold.width(s.name, 11)),
          0.9,
        ),
      textCenter(
        s.title,
        centers[i],
        top + 103,
        fonts.boldItalic,
        11,
        maxWidth: _signerWidth,
      ),
    ],
  ];
}

/// Marques à poser en travers de chaque page. Un document annulé porte
/// « ANNULÉE » (« ANNULÉ » pour un devis) et n'est jamais un brouillon ; un
/// brouillon porte « BROUILLON ».
List<String> watermarkLabels(Document doc, {required bool draft}) {
  if (doc.status == DocStatus.cancelled) {
    return [DocStatus.cancelled.labelFor(doc.type).toUpperCase()];
  }
  return draft ? const ['BROUILLON'] : const [];
}

/// Brouillon au sens du PDF : demandé, et pas annulé.
bool isDraftPdf(Document doc, {required bool draft}) =>
    draft && doc.status != DocStatus.cancelled;

/// Ce que [doc] porte vraiment de [seals] : un brouillon et un document annulé
/// sont toujours sans cachet ni signatures.
SealChoice sealsOn(Document doc, SealChoice seals, {required bool draft}) =>
    draft || doc.status == DocStatus.cancelled ? SealChoice.none : seals;

/// Mot [text] en grand, rouge pâle, en travers de la page.
pw.Widget buildWatermark(PdfFonts fonts, String text) => pw.Positioned.fill(
  child: pw.Center(
    child: pw.Opacity(
      opacity: 0.16,
      child: pw.Transform.rotate(
        angle: 0.9,
        child: pw.Text(
          text,
          softWrap: false,
          style: pw.TextStyle(
            font: fonts.bold.font,
            fontSize: math.min(150, 540 / fonts.bold.width(text, 1)),
            color: PdfColors.red800,
          ),
        ),
      ),
    ),
  ),
);
