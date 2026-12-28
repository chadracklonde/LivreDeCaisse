import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

/// Une police : [font] pour dessiner, et de quoi mesurer un texte avant de le
/// placer.
class PdfFace {
  PdfFace(ByteData data)
    : font = pw.Font.ttf(data),
      _metrics = PdfTtfFont(PdfDocument(), data);

  final pw.Font font;
  final PdfFont _metrics;

  double width(String text, double size) =>
      _metrics.stringMetrics(text).advanceWidth * size;

  /// Vrai si la police sait dessiner ce signe.
  bool supports(int rune) => _metrics.isRuneSupported(rune);
}

/// Les quatre Liberation Sans embarquées dans les PDF.
class PdfFonts {
  const PdfFonts({
    required this.regular,
    required this.bold,
    required this.italic,
    required this.boldItalic,
  });

  final PdfFace regular, bold, italic, boldItalic;
}

Future<PdfFonts>? _fonts;

/// Charge les polices une seule fois ; un échec n'est pas gardé.
Future<PdfFonts> loadPdfFonts() => _fonts ??= _load();

Future<PdfFonts> _load() async {
  Future<PdfFace> face(String style) async =>
      PdfFace(await rootBundle.load('assets/fonts/LiberationSans-$style.ttf'));
  try {
    return PdfFonts(
      regular: await face('Regular'),
      bold: await face('Bold'),
      italic: await face('Italic'),
      boldItalic: await face('BoldItalic'),
    );
  } on Object {
    _fonts = null;
    rethrow;
  }
}

/// Coupe [text] en lignes d'au plus [maxWidth] points : aux mots, et au signe
/// près pour un mot plus large que la ligne. Les retours à la ligne sont
/// gardés, l'espace insécable ne coupe pas.
List<String> wrapText(String text, PdfFace face, double size, double maxWidth) {
  final out = <String>[];
  for (final paragraph in text.trim().split(RegExp(r'\r\n|\r|\n'))) {
    var line = '';
    for (var word in paragraph.split(RegExp(r'[ \t]+'))) {
      if (word.isEmpty) continue;
      final joined = line.isEmpty ? word : '$line $word';
      if (face.width(joined, size) <= maxWidth) {
        line = joined;
        continue;
      }
      if (line.isNotEmpty) out.add(line);
      while (face.width(word, size) > maxWidth) {
        final runes = word.runes.toList();
        if (runes.length == 1) break;
        var n = 1;
        while (n < runes.length &&
            face.width(String.fromCharCodes(runes, 0, n + 1), size) <=
                maxWidth) {
          n++;
        }
        out.add(String.fromCharCodes(runes, 0, n));
        word = String.fromCharCodes(runes, n);
      }
      line = word;
    }
    out.add(line);
  }
  return out;
}

/// [text] coupé en au plus [maxLines] lignes en réduisant la police jusqu'à
/// [minSize], puis en retirant les retours à la ligne. Si ce n'est pas assez,
/// les lignes en trop sont gardées : aucun texte n'est perdu.
({List<String> lines, double size}) fitLines(
  String text,
  PdfFace face, {
  required double size,
  required double minSize,
  required double maxWidth,
  required int maxLines,
}) {
  ({List<String> lines, double size}) attempt(String t) {
    var s = size;
    while (true) {
      final lines = wrapText(t, face, s, maxWidth);
      if (lines.length <= maxLines || s <= minSize) {
        return (lines: lines, size: s);
      }
      s = s - 0.5 < minSize ? minSize : s - 0.5;
    }
  }

  final kept = attempt(text);
  return kept.lines.length <= maxLines
      ? kept
      : attempt(text.replaceAll(RegExp(r'[\r\n]+'), ' '));
}

/// Taille à laquelle [text] tient sur une ligne de [maxWidth] points.
double fitSize(String text, PdfFace face, double size, double maxWidth) {
  final w = face.width(text, size);
  return w <= maxWidth ? size : size * maxWidth / w;
}

/// Texte d'une ligne, le haut de sa boîte à [top].
pw.Widget textAt(
  String text,
  double left,
  double top,
  PdfFace face,
  double size, {
  PdfColor color = PdfColors.black,
}) => pw.Positioned(
  left: left,
  top: top,
  child: pw.Text(
    text,
    softWrap: false,
    maxLines: 1,
    style: pw.TextStyle(font: face.font, fontSize: size, color: color),
  ),
);

/// Texte dont le bord droit est à [right].
pw.Widget textRight(
  String text,
  double right,
  double top,
  PdfFace face,
  double size, {
  PdfColor color = PdfColors.black,
}) =>
    textAt(text, right - face.width(text, size), top, face, size, color: color);

/// Texte centré sur [center], réduit s'il dépasse [maxWidth].
pw.Widget textCenter(
  String text,
  double center,
  double top,
  PdfFace face,
  double size, {
  double maxWidth = double.infinity,
}) {
  final s = fitSize(text, face, size, maxWidth);
  // Une ligne réduite garde à peu près la même ligne de base.
  return textAt(
    text,
    center - face.width(text, s) / 2,
    top + (size - s) * 0.9,
    face,
    s,
  );
}

/// Rectangle plein : filets du tableau, soulignés et barres.
pw.Widget boxAt(
  double left,
  double top,
  double width,
  double height, {
  PdfColor color = PdfColors.black,
}) => pw.Positioned(
  left: left,
  top: top,
  child: pw.Container(width: width, height: height, color: color),
);
