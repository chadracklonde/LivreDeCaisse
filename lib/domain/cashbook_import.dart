import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'member.dart';
import 'money.dart';
import 'operation.dart';
import 'truncate.dart';

/// Taille maximale d'un export lu, en octets.
const int maxCashbookBytes = 5 * 1024 * 1024;

/// Début des identifiants d'opérations reprises de CashBook. Ceux que tire
/// Firestore n'ont pas de `_` : les deux ne se confondent jamais.
const String cashbookIdPrefix = 'cb_';

/// Première borne au-delà de [cashbookIdPrefix] dans l'ordre des
/// identifiants : « ` » suit « _ ».
const String cashbookIdEnd = 'cb`';

const _columns = [
  'Date',
  'Time',
  'Remark',
  'Entry by',
  'Category',
  'Cash In',
  'Cash Out',
  'Balance',
];

const _monthsEn = [
  'january',
  'february',
  'march',
  'april',
  'may',
  'june',
  'july',
  'august',
  'september',
  'october',
  'november',
  'december',
];

/// Catégories de CashBook, en minuscules → les nôtres.
const _categories = {
  'carburant': 'transportLogistique',
  'emprunt': 'apportFinancement',
  'couverture médiatique': 'prestations',
};

/// Le fichier entier est refusé ; [messageFr] dit pourquoi.
class CashbookFormatException implements Exception {
  const CashbookFormatException(this.messageFr);

  final String messageFr;

  @override
  String toString() => messageFr;
}

/// Une ligne d'un export CashBook, en francs congolais.
class CashbookLine {
  const CashbookLine({
    required this.row,
    required this.date,
    required this.minutes,
    required this.remark,
    required this.author,
    required this.category,
    required this.inCents,
    required this.outCents,
    required this.balanceCents,
    required this.rank,
  });

  /// Ligne du fichier, l'en-tête étant la 1.
  final int row;

  /// Jour à minuit UTC, et minutes depuis minuit.
  final DateTime date;
  final int minutes;
  final String remark, author, category;

  /// Un seul des deux montants n'est pas nul.
  final int inCents, outCents;
  final int balanceCents;

  /// 1, 2… parmi les lignes identiques.
  final int rank;

  int get effectCents => inCents - outCents;
}

/// Un export lu et contrôlé ; [lines] n'est jamais vide et garde l'ordre du
/// fichier, du plus ancien au plus récent.
class CashbookFile {
  const CashbookFile(this.lines);

  final List<CashbookLine> lines;

  /// Solde avant la première ligne : zéro pour un export complet.
  int get openingCents => lines.first.balanceCents - lines.first.effectCents;
  int get totalInCents => lines.fold(0, (sum, l) => sum + l.inCents);
  int get totalOutCents => lines.fold(0, (sum, l) => sum + l.outCents);
  int get finalCents => lines.last.balanceCents;

  /// Lignes identiques à une ligne précédente : gardées, elles comptent.
  int get repeatedCount => lines.where((l) => l.rank > 1).length;
}

const _nothingDone = "Rien n'a été importé.";

const cashbookTooLarge = CashbookFormatException(
  'Ce fichier est trop lourd (5 Mo au maximum). $_nothingDone',
);

/// Lit un export CashBook. Le moindre doute refuse le fichier entier
/// ([CashbookFormatException]) : il n'y a pas d'import à moitié juste.
CashbookFile parseCashbook(Uint8List bytes) {
  if (bytes.length > maxCashbookBytes) {
    throw cashbookTooLarge;
  }
  final String text;
  try {
    // `decode` ôte la marque d'ordre des octets (BOM).
    text = utf8.decode(bytes);
  } on FormatException {
    throw const CashbookFormatException(
      'Le texte de ce fichier est illisible. $_nothingDone',
    );
  }
  final records = _records(text.replaceAll('\r\n', '\n'));
  if (!_isHeader(records.first)) {
    throw const CashbookFormatException(
      "Ce fichier n'est pas un export CashBook.",
    );
  }
  if (records.length == 1) {
    throw const CashbookFormatException(
      'Ce fichier ne contient aucune ligne. $_nothingDone',
    );
  }

  final lines = <CashbookLine>[];
  final bad = <int>[];
  final ranks = <String, int>{};
  for (var i = 1; i < records.length; i++) {
    final line = _line(i + 1, records[i], ranks);
    line == null ? bad.add(i + 1) : lines.add(line);
  }
  if (bad.isNotEmpty) {
    final some = bad.take(5).join(', ');
    throw CashbookFormatException(
      '${bad.length == 1 ? 'Ligne illisible' : 'Lignes illisibles'} : '
      '$some${bad.length > 5 ? '…' : '.'} $_nothingDone',
    );
  }
  for (var i = 1; i < lines.length; i++) {
    final l = lines[i];
    if (l.balanceCents != lines[i - 1].balanceCents + l.effectCents) {
      throw CashbookFormatException(
        'La colonne Balance ne correspond pas à partir de la ligne ${l.row}. '
        'Le fichier est incomplet, modifié ou dans un autre ordre. '
        '$_nothingDone',
      );
    }
  }
  return CashbookFile(List.unmodifiable(lines));
}

bool _isHeader(List<String>? record) =>
    record != null &&
    record.length == _columns.length &&
    record.indexed.every((c) => c.$2 == _columns[c.$1]);

/// Lignes du texte CSV, sans les lignes vides de la fin ; `null` pour une ligne
/// dont les guillemets sont mal formés. Toujours au moins une.
List<List<String>?> _records(String text) {
  final records = <List<String>?>[];
  var fields = <String>[];
  var valid = true;
  var i = 0;
  while (true) {
    if (i < text.length && text[i] == '"') {
      final field = StringBuffer();
      i++;
      while (true) {
        final end = text.indexOf('"', i);
        if (end < 0) {
          valid = false; // Guillemet jamais fermé.
          i = text.length;
          break;
        }
        field.write(text.substring(i, end));
        i = end + 1;
        if (i >= text.length || text[i] != '"') break;
        field.write('"');
        i++;
      }
      fields.add(field.toString());
      if (i < text.length && text[i] != ',' && text[i] != '\n') valid = false;
    } else {
      fields.add('');
    }
    // Champ sans guillemets, ou reste mal placé après un guillemet fermé.
    final start = i;
    while (i < text.length && text[i] != ',' && text[i] != '\n') {
      i++;
    }
    fields.last += text.substring(start, i);
    if (i < text.length && text[i] == ',') {
      i++;
      continue;
    }
    records.add(valid ? fields : null);
    fields = <String>[];
    valid = true;
    if (i >= text.length) break;
    i++;
  }
  while (records.length > 1 && _isBlank(records.last)) {
    records.removeLast();
  }
  return records;
}

bool _isBlank(List<String>? record) =>
    record != null && record.length == 1 && record.single.trim().isEmpty;

/// Ligne lue, ou `null` si elle est illisible. [ranks] compte les lignes déjà
/// vues, par contenu.
CashbookLine? _line(int row, List<String>? record, Map<String, int> ranks) {
  if (record == null || record.length != _columns.length) return null;
  final [day, time, remark, author, category, cashIn, cashOut, balance] =
      record;
  final date = _date(day);
  final minutes = _minutes(time);
  final inCents = _amount(cashIn);
  final outCents = _amount(cashOut);
  final balanceCents = _balance(balance);
  if (date == null ||
      minutes == null ||
      inCents == null ||
      outCents == null ||
      balanceCents == null ||
      (inCents == 0) == (outCents == 0)) {
    return null;
  }
  final rank = ranks.update(
    jsonEncode([dateToMs(date), minutes, remark, inCents, outCents]),
    (n) => n + 1,
    ifAbsent: () => 1,
  );
  return CashbookLine(
    row: row,
    date: date,
    minutes: minutes,
    remark: remark,
    author: author,
    category: category,
    inCents: inCents,
    outCents: outCents,
    balanceCents: balanceCents,
    rank: rank,
  );
}

final _dateRe = RegExp(r'^(\d{1,2}) ([A-Za-z]+) (\d{4})$');
final _timeRe = RegExp(r'^(\d{1,2}):(\d{2}) (am|pm)$', caseSensitive: false);
final _amountRe = RegExp(r'^\d{1,12}$');
final _balanceRe = RegExp(r'^-?\d{1,13}$');

/// `01 November 2023`, dans les bornes des règles : après le 1er janvier 1970,
/// avant 2100.
DateTime? _date(String text) {
  final m = _dateRe.firstMatch(text.trim());
  if (m == null) return null;
  final day = int.parse(m.group(1)!), year = int.parse(m.group(3)!);
  final month = _monthsEn.indexOf(m.group(2)!.toLowerCase()) + 1;
  if (month == 0 || year < 1970 || year > 2099) return null;
  final date = DateTime.utc(year, month, day);
  // Le 31 février deviendrait le 2 mars.
  if (date.day != day || date.month != month) return null;
  return date.millisecondsSinceEpoch > 0 ? date : null;
}

/// `10:58 am` → 658 ; `12:05 am` → 5.
int? _minutes(String text) {
  final m = _timeRe.firstMatch(text.trim());
  if (m == null) return null;
  final hour = int.parse(m.group(1)!), minute = int.parse(m.group(2)!);
  if (hour < 1 || hour > 12 || minute > 59) return null;
  final pm = m.group(3)!.toLowerCase() == 'pm';
  return (hour % 12 + (pm ? 12 : 0)) * 60 + minute;
}

/// Francs entiers en centimes ; 0 pour une case vide, `null` si illisible, nul
/// ou trop grand.
int? _amount(String text) {
  final t = text.trim();
  if (t.isEmpty) return 0;
  if (!_amountRe.hasMatch(t)) return null;
  final cents = int.parse(t) * 100;
  return cents < 1 || cents > maxAmountCents ? null : cents;
}

int? _balance(String text) {
  final t = text.trim();
  return _balanceRe.hasMatch(t) ? int.parse(t) * 100 : null;
}

/// Identifiant de l'opération tirée de [line] dans [bookId], toujours le même
/// pour la même ligne : c'est lui qui empêche de la compter deux fois. Ne jamais
/// changer ce calcul. Ni l'auteur, ni la catégorie, ni le solde n'y entrent.
String cashbookOpId(String bookId, CashbookLine line) {
  final identity = jsonEncode([
    bookId,
    dateToMs(line.date),
    line.minutes,
    line.remark,
    line.inCents,
    line.outCents,
    line.rank,
  ]);
  final hash = sha256.convert(utf8.encode(identity)).toString();
  return '$cashbookIdPrefix${hash.substring(0, 40)}';
}

/// Opération à enregistrer pour [line]. Son auteur est [by], qui importe : les
/// règles l'exigent ; celui de CashBook est dans la note.
Operation cashbookOperation(
  CashbookLine line, {
  required String bookId,
  required Member by,
  required int rateX100,
  required DateTime createdAt,
}) {
  final remark = line.remark.trim();
  final title = truncate(remark, 120).trimRight();
  final author = line.author.trim(), category = line.category.trim();
  String two(int n) => n.toString().padLeft(2, '0');
  final time = '${two(line.minutes ~/ 60)}:${two(line.minutes % 60)}';
  final note = [
    'Repris de CashBook.',
    author.isEmpty
        ? 'Auteur non indiqué, à $time.'
        : 'Saisi par $author à $time.',
    'Catégorie : ${category.isEmpty ? 'aucune' : category}.',
    if (title != remark) 'Remarque : $remark',
  ].join(' ');
  return Operation(
    id: cashbookOpId(bookId, line),
    bookId: bookId,
    kind: line.inCents > 0 ? OpKind.entree : OpKind.sortie,
    title: title.isEmpty ? 'Sans libellé' : title,
    currency: Currency.cdf,
    amountCents: line.inCents + line.outCents,
    rateX100: rateX100,
    date: line.date,
    categoryId: _categories[category.toLowerCase()] ?? 'autre',
    note: truncate(note, 500),
    status: OpStatus.active,
    createdByUid: by.uid,
    createdByName: by.displayName,
    createdAt: createdAt,
    createdAsInterim: false,
    updatedAt: null,
    lastAuditId: null,
    hasAttachment: false,
    rev: 1,
    transferId: null,
    toCurrency: null,
    toAmountCents: null,
  );
}
