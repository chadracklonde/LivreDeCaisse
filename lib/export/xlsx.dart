import 'dart:convert';
import 'dart:math' show max;
import 'dart:typed_data';

import 'package:archive/archive.dart';

import '../domain/truncate.dart';

/// Case d'une feuille, commune à Excel et au CSV.
sealed class Cell {
  const Cell();
}

/// Texte, jamais lu comme une formule.
class TextCell extends Cell {
  const TextCell(this.text, {this.bold = false});

  final String text;
  final bool bold;
}

/// Montant en centimes ; la devise est dite par le titre de la colonne.
class MoneyCell extends Cell {
  const MoneyCell(this.cents, {this.bold = false});

  final int cents;
  final bool bold;
}

/// Jour du calendrier, à minuit UTC en millisecondes.
class DateCell extends Cell {
  const DateCell(this.dayMs);

  final int dayMs;
}

class EmptyCell extends Cell {
  const EmptyCell();
}

class Sheet {
  const Sheet(this.name, this.rows);

  /// Nom voulu ; [buildXlsx] l'adapte à ce qu'Excel accepte.
  final String name;
  final List<List<Cell>> rows;
}

/// [cents] avec deux décimales après [separator], sans passer par un `double` :
/// `-5` → `-0.05`.
String decimalAmount(int cents, String separator) {
  final abs = cents.abs();
  return '${cents < 0 ? '-' : ''}${abs ~/ 100}$separator'
      '${(abs % 100).toString().padLeft(2, '0')}';
}

/// [text] sans les signes invisibles interdits en XML ; les tabulations et les
/// retours à la ligne restent.
String withoutControls(String text) =>
    text.replaceAll(RegExp(r'[\x00-\x08\x0B\x0C\x0E-\x1F\uFFFE\uFFFF]'), '');

/// Longueurs maximales d'Excel : nom de feuille, texte d'une case. Au-delà,
/// [buildXlsx] coupe.
const _maxSheetName = 31;
const maxCellText = 32767;

/// Lignes et colonnes d'une feuille, au plus.
const maxSheetRows = 1048576, maxSheetColumns = 16384;

/// Feuille qu'Excel ne lirait pas en entier ; [messageFr] dit laquelle.
class SheetTooLarge implements Exception {
  const SheetTooLarge(this.messageFr);

  final String messageFr;

  @override
  String toString() => messageFr;
}

/// Lève [SheetTooLarge] si la feuille [name] dépasse ce qu'Excel lit : il en
/// laisserait le reste de côté.
void checkSheetSize(String name, {required int rows, required int columns}) {
  final limit = rows > maxSheetRows
      ? '1\u202f048\u202f576 lignes'
      : columns > maxSheetColumns
      ? '16\u202f384 colonnes'
      : null;
  if (limit == null) return;
  throw SheetTooLarge(
    "La feuille « $name » dépasse $limit, le plus qu'Excel puisse lire : le "
    "fichier n'a pas été fait.",
  );
}

/// Rang des styles dans `cellXfs` de [_styles].
const _bold = 1, _money = 2, _moneyBold = 3, _date = 4;

const _xml = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n';
const _main = 'http://schemas.openxmlformats.org/spreadsheetml/2006/main';
const _package = 'http://schemas.openxmlformats.org/package/2006';
const _office =
    'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
const _type = 'application/vnd.openxmlformats-officedocument.spreadsheetml';

const _styles =
    '$_xml<styleSheet xmlns="$_main">'
    '<numFmts count="1"><numFmt numFmtId="164" formatCode="dd/mm/yyyy"/>'
    '</numFmts>'
    '<fonts count="2"><font><sz val="11"/><name val="Calibri"/></font>'
    '<font><b/><sz val="11"/><name val="Calibri"/></font></fonts>'
    '<fills count="2"><fill><patternFill patternType="none"/></fill>'
    '<fill><patternFill patternType="gray125"/></fill></fills>'
    '<borders count="1"><border><left/><right/><top/><bottom/><diagonal/>'
    '</border></borders>'
    '<cellStyleXfs count="1">'
    '<xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>'
    '<cellXfs count="5">'
    '<xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>'
    '<xf numFmtId="0" fontId="1" fillId="0" borderId="0" xfId="0" '
    'applyFont="1"/>'
    // 4 : format « #,##0.00 » d'Excel, affiché selon la langue du poste.
    '<xf numFmtId="4" fontId="0" fillId="0" borderId="0" xfId="0" '
    'applyNumberFormat="1"/>'
    '<xf numFmtId="4" fontId="1" fillId="0" borderId="0" xfId="0" '
    'applyNumberFormat="1" applyFont="1"/>'
    '<xf numFmtId="164" fontId="0" fillId="0" borderId="0" xfId="0" '
    'applyNumberFormat="1"/>'
    '</cellXfs>'
    '<cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/>'
    '</cellStyles></styleSheet>';

/// Classeur Excel (`.xlsx`). Lève [ArgumentError] sans aucune feuille, et
/// [SheetTooLarge] pour une feuille trop grande.
Uint8List buildXlsx(List<Sheet> sheets) {
  if (sheets.isEmpty) {
    throw ArgumentError.value(sheets, 'sheets', 'Aucune feuille');
  }
  for (final Sheet(:name, :rows) in sheets) {
    checkSheetSize(
      name,
      rows: rows.length,
      columns: rows.fold(0, (most, row) => max(most, row.length)),
    );
  }
  final names = _sheetNames([for (final s in sheets) s.name]);
  final ids = [for (var i = 1; i <= sheets.length; i++) i];
  final files = {
    '[Content_Types].xml':
        '$_xml<Types xmlns="$_package/content-types">'
        '<Default Extension="rels" ContentType='
        '"application/vnd.openxmlformats-package.relationships+xml"/>'
        '<Default Extension="xml" ContentType="application/xml"/>'
        '<Override PartName="/xl/workbook.xml" '
        'ContentType="$_type.sheet.main+xml"/>'
        '<Override PartName="/xl/styles.xml" ContentType="$_type.styles+xml"/>'
        '${[for (final i in ids) '<Override PartName="/xl/worksheets/sheet$i.xml" ContentType="$_type.worksheet+xml"/>'].join()}'
        '</Types>',
    '_rels/.rels':
        '$_xml<Relationships xmlns="$_package/relationships">'
        '<Relationship Id="rId1" Type="$_office/officeDocument" '
        'Target="xl/workbook.xml"/></Relationships>',
    'xl/workbook.xml':
        '$_xml<workbook xmlns="$_main" xmlns:r="$_office"><sheets>'
        '${[for (final i in ids) '<sheet name="${_escape(names[i - 1])}" sheetId="$i" r:id="rId$i"/>'].join()}'
        '</sheets></workbook>',
    'xl/_rels/workbook.xml.rels':
        '$_xml<Relationships xmlns="$_package/relationships">'
        '${[for (final i in ids) '<Relationship Id="rId$i" Type="$_office/worksheet" Target="worksheets/sheet$i.xml"/>'].join()}'
        '<Relationship Id="rId${sheets.length + 1}" Type="$_office/styles" '
        'Target="styles.xml"/></Relationships>',
    'xl/styles.xml': _styles,
    for (final i in ids)
      'xl/worksheets/sheet$i.xml': _worksheet(sheets[i - 1].rows),
  };
  final archive = Archive();
  for (final MapEntry(:key, :value) in files.entries) {
    archive.addFile(ArchiveFile.bytes(key, utf8.encode(value)));
  }
  return ZipEncoder().encodeBytes(archive);
}

String _worksheet(List<List<Cell>> rows) {
  final out = StringBuffer('$_xml<worksheet xmlns="$_main">');
  final widths = _widths(rows);
  if (widths.isNotEmpty) {
    out.write('<cols>');
    for (final (i, w) in widths.indexed) {
      out.write(
        '<col min="${i + 1}" max="${i + 1}" width="$w" customWidth="1"/>',
      );
    }
    out.write('</cols>');
  }
  out.write('<sheetData>');
  for (final (r, row) in rows.indexed) {
    out.write('<row r="${r + 1}">');
    for (final (c, cell) in row.indexed) {
      _writeCell(out, cell, '${_column(c)}${r + 1}');
    }
    out.write('</row>');
  }
  out.write('</sheetData></worksheet>');
  return out.toString();
}

void _writeCell(StringBuffer out, Cell cell, String ref) {
  switch (cell) {
    case EmptyCell():
      return;
    case TextCell(:final text, :final bold):
      final style = bold ? ' s="$_bold"' : '';
      out.write(
        '<c r="$ref"$style t="inlineStr"><is><t xml:space="preserve">'
        '${_cellText(text)}</t></is></c>',
      );
    case MoneyCell(:final cents, :final bold):
      out.write(
        '<c r="$ref" s="${bold ? _moneyBold : _money}">'
        '<v>${decimalAmount(cents, '.')}</v></c>',
      );
    case DateCell(:final dayMs):
      final days = DateTime.fromMillisecondsSinceEpoch(
        dayMs,
        isUtc: true,
      ).difference(DateTime.utc(1899, 12, 30)).inDays;
      out.write('<c r="$ref" s="$_date"><v>$days</v></c>');
  }
}

/// Largeur de chaque colonne, en signes. Une ligne d'une seule case (titre,
/// note) déborde à droite et ne compte pas.
List<int> _widths(List<List<Cell>> rows) {
  final widths = <int>[];
  for (final row in rows) {
    if (row.length < 2) continue;
    for (final (i, cell) in row.indexed) {
      if (i == widths.length) widths.add(10);
      final length = switch (cell) {
        TextCell(:final text) => text.length,
        // Place des séparateurs de milliers.
        MoneyCell(:final cents) => decimalAmount(cents, ',').length * 4 ~/ 3,
        DateCell() => 10,
        EmptyCell() => 0,
      };
      if (length + 2 > widths[i]) widths[i] = (length + 2).clamp(10, 60);
    }
  }
  return widths;
}

/// Lettres de la colonne [index] : 0 → `A`, 27 → `AB`.
String _column(int index) {
  var name = '';
  for (var n = index + 1; n > 0; n = (n - 1) ~/ 26) {
    name = String.fromCharCode(65 + (n - 1) % 26) + name;
  }
  return name;
}

String _cellText(String text) {
  final clean = withoutControls(text)
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n');
  return _escape(
    // Excel lirait `_x0041_` comme le signe de code 41.
    truncate(
      clean,
      maxCellText,
    ).replaceAllMapped(RegExp('_(?=x[0-9A-Fa-f]{4}_)'), (_) => '_x005F_'),
  );
}

String _escape(String text) => text
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');

/// Noms acceptés par Excel : sans `: \ / ? * [ ]` ni apostrophe au bord, 31
/// signes au plus, tous différents sans tenir compte de la casse.
List<String> _sheetNames(List<String> asked) {
  // « History » est réservé par Excel.
  final used = {'history'};
  return [
    for (final name in asked)
      () {
        final clean = _trimName(
          withoutControls(name)
              .replaceAll(RegExp(r'[:\\/?*\[\]]'), '')
              .replaceAll(RegExp(r'\s+'), ' '),
        );
        final base = clean.isEmpty ? 'Feuille' : clean;
        var unique = _trimName(truncate(base, _maxSheetName));
        for (var n = 2; !used.add(unique.toLowerCase()); n++) {
          final suffix = ' ($n)';
          final start = truncate(base, _maxSheetName - suffix.length);
          unique = '${start.trimRight()}$suffix';
        }
        return unique;
      }(),
  ];
}

String _trimName(String name) =>
    name.replaceAll(RegExp(r"^[\s']+|[\s']+$"), '');
