import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/export/xlsx.dart';
import 'package:xml/xml.dart';

/// Contenu de chaque fichier du classeur.
Map<String, String> parts(Uint8List xlsx) => {
  for (final f in ZipDecoder().decodeBytes(xlsx))
    f.name: utf8.decode(f.content),
};

String sheet(List<List<Cell>> rows) =>
    parts(buildXlsx([Sheet('Feuille', rows)]))['xl/worksheets/sheet1.xml']!;

String cell(Cell c) => sheet([
  [c],
]);

/// Texte de la première case, relu par un lecteur XML.
String text(String value) =>
    XmlDocument.parse(cell(TextCell(value)))
        .findAllElements('t')
        .single
        .innerText;

List<String> names(List<String> asked) => [
  for (final s in XmlDocument.parse(
    parts(
      buildXlsx([for (final n in asked) Sheet(n, const [])]),
    )['xl/workbook.xml']!,
  ).findAllElements('sheet'))
    s.getAttribute('name')!,
];

void main() {
  test('les fichiers attendus, en XML bien formé', () {
    final files = parts(
      buildXlsx([
        const Sheet('A', [
          [TextCell('Un', bold: true), EmptyCell(), MoneyCell(1, bold: true)],
        ]),
        const Sheet('B', []),
      ]),
    );
    expect(
      files.keys,
      containsAll([
        '[Content_Types].xml',
        '_rels/.rels',
        'xl/workbook.xml',
        'xl/_rels/workbook.xml.rels',
        'xl/styles.xml',
        'xl/worksheets/sheet1.xml',
        'xl/worksheets/sheet2.xml',
      ]),
    );
    for (final MapEntry(:key, :value) in files.entries) {
      expect(() => XmlDocument.parse(value), returnsNormally, reason: key);
    }
  });

  test('montants écrits à partir de l\'entier', () {
    expect(cell(const MoneyCell(-123456)), contains('<v>-1234.56</v>'));
    expect(cell(const MoneyCell(5)), contains('<v>0.05</v>'));
    expect(cell(const MoneyCell(-5)), contains('<v>-0.05</v>'));
    expect(cell(const MoneyCell(0)), contains('<v>0.00</v>'));
    expect(
      cell(const MoneyCell(100000000001)),
      contains('<v>1000000000.01</v>'),
    );
  });

  test('date : jours depuis le 30 décembre 1899, au format français', () {
    final files = parts(
      buildXlsx([
        Sheet('A', [
          [DateCell(DateTime.utc(2026, 12, 24).millisecondsSinceEpoch)],
        ]),
      ]),
    );
    final c = XmlDocument.parse(files['xl/worksheets/sheet1.xml']!)
        .findAllElements('c')
        .single;
    expect(c.getElement('v')!.innerText, '46380');
    final styles = XmlDocument.parse(files['xl/styles.xml']!);
    final xf = styles
        .findAllElements('cellXfs')
        .single
        .childElements
        .elementAt(int.parse(c.getAttribute('s')!));
    final format = styles
        .findAllElements('numFmt')
        .singleWhere(
          (f) => f.getAttribute('numFmtId') == xf.getAttribute('numFmtId'),
        );
    expect(format.getAttribute('formatCode'), 'dd/mm/yyyy');
  });

  test('un titre qui ressemble à une formule reste du texte', () {
    for (final t in ['=SUM(A1)', '+1', '-1', '@A1', '\t=1+1', '\r=1+1']) {
      final xml = cell(TextCell(t));
      expect(xml, contains('t="inlineStr"'), reason: t);
      expect(xml, isNot(contains('<f')), reason: t);
      expect(xml, isNot(contains('<v>')), reason: t);
    }
    expect(text('=SUM(A1)'), '=SUM(A1)');
  });

  test('signes spéciaux, espaces et signes interdits', () {
    expect(text(' A & B <c> "d"'), ' A & B <c> "d"');
    expect(cell(const TextCell(' A')), contains('xml:space="preserve"'));
    expect(text('A\u0001B\uFFFEC'), 'ABC');
    expect(text('Une\r\ndeux\ttrois'), 'Une\ndeux\ttrois');
    expect(text('Fête 🎉'), 'Fête 🎉');
    // Excel lirait `_x0041_` comme « A ».
    expect(text('_x0041_'), '_x005F_x0041_');
    // Excel refuse un texte plus long.
    expect(text('a' * 40000), hasLength(32767));
  });

  test('cases repérées par colonne, cases vides sautées', () {
    final refs = XmlDocument.parse(
      sheet([
        const [TextCell('a')],
        [for (var i = 0; i < 27; i++) const EmptyCell(), const MoneyCell(1)],
      ]),
    ).findAllElements('c').map((c) => c.getAttribute('r'));
    expect(refs, ['A1', 'AB2']);
  });

  test('noms de feuille acceptés par Excel', () {
    expect(names(['Caisse / Banque [1]']), ['Caisse Banque 1']);
    expect(names([r"'a:b\c?d*e'"]), ['abcde']);
    expect(names(['x' * 40]).single, hasLength(31));
    expect(names(['Caisse', 'caisse', 'CAISSE']), [
      'Caisse',
      'caisse (2)',
      'CAISSE (3)',
    ]);
    expect(names(['Caisse (2)', 'Caisse', 'caisse']), [
      'Caisse (2)',
      'Caisse',
      'caisse (3)',
    ]);
    final long = names(['${'x' * 31}1', '${'x' * 31}2']);
    expect(long.last, '${'x' * 27} (2)');
    expect(names(['[]', '']), ['Feuille', 'Feuille (2)']);
    // Nom réservé par Excel.
    expect(names(['History']), ['History (2)']);
  });

  test("plus de lignes ou de colonnes qu'Excel n'en lit : refusé et dit", () {
    Matcher refused(String size) => throwsA(
      isA<SheetTooLarge>().having(
        (e) => e.messageFr.replaceAll('\u202f', ' '),
        'message',
        allOf(contains('« Journal »'), contains(size)),
      ),
    );
    expect(
      () => buildXlsx([
        Sheet('Journal', List.filled(maxSheetRows + 1, const [])),
      ]),
      refused('1 048 576 lignes'),
    );
    expect(
      () => buildXlsx([
        Sheet('Journal', [
          const [],
          List.filled(maxSheetColumns + 1, const EmptyCell()),
        ]),
      ]),
      refused('16 384 colonnes'),
    );
    expect(
      buildXlsx([
        Sheet('Journal', [List.filled(maxSheetColumns, const EmptyCell())]),
      ]),
      isNotEmpty,
    );
  });

  test('sans feuille : refusé', () {
    expect(() => buildXlsx(const []), throwsArgumentError);
  });
}
