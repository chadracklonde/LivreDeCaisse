import 'dart:convert';
import 'dart:typed_data';

/// En-tête d'un export CashBook.
const cashbookHeader =
    'Date,Time,Remark,Entry by,Category,Cash In,Cash Out,Balance';

/// Une ligne inventée d'export CashBook, en francs entiers.
class CashRow {
  const CashRow(
    this.date,
    this.time,
    this.remark, {
    this.author = 'Auteur A',
    this.category = '',
    this.cashIn,
    this.cashOut,
  });

  final String date, time, remark, author, category;
  final int? cashIn, cashOut;
}

String _field(String text, bool quoted) =>
    quoted || text.contains(RegExp('[",\r\n]'))
    ? '"${text.replaceAll('"', '""')}"'
    : text;

/// Texte d'un export, Balance calculée en partant de [opening].
String cashbookCsv(
  List<CashRow> rows, {
  int opening = 0,
  String eol = '\n',
  bool bom = true,
  bool quoted = false,
  bool lastEol = false,
}) {
  var balance = opening;
  final lines = [cashbookHeader];
  for (final r in rows) {
    balance += (r.cashIn ?? 0) - (r.cashOut ?? 0);
    lines.add(
      [
        r.date,
        r.time,
        r.remark,
        r.author,
        r.category,
        '${r.cashIn ?? ''}',
        '${r.cashOut ?? ''}',
        '$balance',
      ].map((f) => _field(f, quoted)).join(','),
    );
  }
  return '${bom ? '\uFEFF' : ''}${lines.join(eol)}${lastEol ? eol : ''}';
}

Uint8List cashbookBytes(String text) => Uint8List.fromList(utf8.encode(text));

/// Huit lignes : un doublon exact (lignes 3 et 4 du fichier), une remarque et
/// un auteur vides, un solde négatif en route, les trois catégories connues et
/// une inconnue. Entrées 18 500 FC, sorties 12 500 FC, solde final 6 000 FC.
const smallRows = [
  CashRow(
    '02 November 2023',
    '9:05 am',
    "Don de l'association Exemple",
    category: 'Emprunt',
    cashIn: 10000,
  ),
  CashRow(
    '02 November 2023',
    '10:58 am',
    'Achat de stylos, cahiers',
    category: 'Carburant',
    cashOut: 1500,
  ),
  CashRow(
    '02 November 2023',
    '10:58 am',
    'Achat de stylos, cahiers',
    category: 'Carburant',
    cashOut: 1500,
  ),
  CashRow(
    '03 November 2023',
    '12:05 pm',
    '',
    author: 'Auteur B',
    cashOut: 9000,
  ),
  CashRow(
    '04 November 2023',
    '3:20 pm',
    'Émission « Exemple »',
    author: '',
    category: 'Couverture médiatique',
    cashIn: 5000,
  ),
  CashRow(
    '05 December 2023',
    '8:00 am',
    'Vente de cassettes',
    category: 'Catégorie inventée',
    cashIn: 2500,
  ),
  CashRow('05 December 2023', '12:05 am', 'Craies', cashOut: 500),
  CashRow(
    '10 January 2024',
    '1:15 pm',
    'Don de Personne Fictive',
    cashIn: 1000,
  ),
];

Uint8List smallFile() => cashbookBytes(cashbookCsv(smallRows));

const _months = [
  'January',
  'February',
  'March',
  'April',
  'May',
  'June',
  'July',
  'August',
  'September',
  'October',
  'November',
  'December',
];

/// [count] lignes inventées, réparties sur plusieurs années.
List<CashRow> manyRows([int count = 1325]) => [
  for (var i = 0; i < count; i++)
    CashRow(
      '${(i % 28 + 1).toString().padLeft(2, '0')} '
          '${_months[i ~/ 28 % 12]} ${2020 + i ~/ 336}',
      '${i % 12 + 1}:${(i % 60).toString().padLeft(2, '0')} '
          '${i.isEven ? 'am' : 'pm'}',
      'Essai numéro ${i + 1}',
      author: i % 3 == 0 ? 'Auteur B' : 'Auteur A',
      cashIn: i % 3 == 0 ? 1000 + i : null,
      cashOut: i % 3 == 0 ? null : 100 + i % 7,
    ),
];
