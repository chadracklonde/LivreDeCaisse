import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/export/csv.dart';
import 'package:livre_de_caisse/export/xlsx.dart';

String csv(List<List<Cell>> rows) => utf8.decode(buildCsv(rows).sublist(3));

String text(String value) => csv([
  [TextCell(value)],
]);

void main() {
  test('BOM, point-virgule et fin de ligne', () {
    final rows = [
      const [TextCell('Été'), EmptyCell(), MoneyCell(123456)],
      <Cell>[],
      [DateCell(DateTime.utc(2026, 12, 4).millisecondsSinceEpoch)],
    ];
    expect(buildCsv(rows).take(3), [0xEF, 0xBB, 0xBF]);
    expect(csv(rows), 'Été;;1234,56\r\n\r\n04/12/2026\r\n');
  });

  test('montants : virgule décimale, jamais d\'apostrophe', () {
    expect(
      csv(const [
        [MoneyCell(-123456), MoneyCell(5), MoneyCell(-5), MoneyCell(0)],
      ]),
      '-1234,56;0,05;-0,05;0,00\r\n',
    );
  });

  test('guillemets', () {
    expect(text('a "b"'), '"a ""b"""\r\n');
    expect(text('a;b'), '"a;b"\r\n');
    expect(text('a\nb'), '"a\nb"\r\n');
    expect(text('a, b'), 'a, b\r\n');
  });

  test('une formule est précédée d\'une apostrophe', () {
    expect(text('=1+1'), "'=1+1\r\n");
    expect(text('+1'), "'+1\r\n");
    expect(text('-1'), "'-1\r\n");
    expect(text('@A1'), "'@A1\r\n");
    expect(text('\t=1'), "'\t=1\r\n");
    expect(text('\r=1'), '"\'\r=1"\r\n');
    expect(text('=A1;"b"'), '"\'=A1;""b"""\r\n');
    expect(text('a=1'), 'a=1\r\n');
    // Un signe invisible ne cache pas la formule.
    expect(text('\u0001=1'), "'=1\r\n");
  });

  test('formule cachée derrière des espaces, ou en pleine chasse', () {
    for (final before in [
      ' ',
      '   ',
      '\u00A0',
      '\u202F',
      '\u200B',
      '\u2060',
      '\uFEFF',
      ' \uFEFF\u00A0',
    ]) {
      for (final sign in ['=', '+', '-', '@']) {
        expect(text('$before${sign}A1'), "'$before${sign}A1\r\n");
      }
    }
    for (final sign in ['＝', '＋', '－', '＠']) {
      expect(text('${sign}A1'), "'${sign}A1\r\n");
      expect(text(' ${sign}A1'), "' ${sign}A1\r\n");
    }
    expect(text(' a=1'), ' a=1\r\n');
    expect(text('\u00A0Fête - midi'), '\u00A0Fête - midi\r\n');
  });
}
