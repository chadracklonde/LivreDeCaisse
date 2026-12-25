import 'dart:convert';
import 'dart:typed_data';

import 'xlsx.dart';

/// Fichier CSV pour Excel en français : point-virgule, virgule décimale, UTF-8
/// avec BOM.
Uint8List buildCsv(List<List<Cell>> rows) {
  final out = StringBuffer();
  for (final row in rows) {
    out
      ..write(row.map(_field).join(';'))
      ..write('\r\n');
  }
  return Uint8List.fromList([0xEF, 0xBB, 0xBF, ...utf8.encode('$out')]);
}

String _field(Cell cell) => switch (cell) {
  EmptyCell() => '',
  MoneyCell(:final cents) => decimalAmount(cents, ','),
  DateCell(:final dayMs) => _date(dayMs),
  TextCell(:final text) => _text(text),
};

String _date(int dayMs) {
  final d = DateTime.fromMillisecondsSinceEpoch(dayMs, isUtc: true);
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(d.day)}/${two(d.month)}/${d.year}';
}

/// Début lu comme une formule : un signe `=`, `+`, `-` ou `@`, même en pleine
/// chasse ou caché derrière des espaces et des signes invisibles, que certains
/// tableurs retirent.
final _formula = RegExp(
  r'^(?:[\t\r\n]|[\s\p{Cc}\p{Cf}]*[=+\-@＝＋－＠])',
  unicode: true,
);

/// Une apostrophe empêche le tableur de lire le texte comme une formule.
String _text(String text) {
  final clean = withoutControls(text);
  final safe = clean.startsWith(_formula) ? "'$clean" : clean;
  return safe.contains(RegExp('[;"\r\n]'))
      ? '"${safe.replaceAll('"', '""')}"'
      : safe;
}
