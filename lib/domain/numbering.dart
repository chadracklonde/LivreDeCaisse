import 'document.dart';
import 'receipt.dart';

/// Nombre de chiffres du premier numéro de l'année, pour toutes les séries :
/// `0001`.
const int yearStartWidth = 4;

/// Suite de chiffres d'un numéro, avec sa position.
final _digitRun = RegExp(r'\d+');

/// L'année parmi les suites [runs] d'un numéro : voir [nextNumber].
Match? _yearRun(List<RegExpMatch> runs) {
  Match? year;
  for (final m in runs.skip(1)) {
    final text = m.group(0)!;
    final value = int.parse(text);
    if (text.length == 4 && value >= 1990 && value <= 2099) year = m;
  }
  return year;
}

/// Année que porte [number] (`0150/DR/RTC-MALI/2026` → 2026), ou `null`.
int? yearOfNumber(String number) {
  try {
    return switch (_yearRun(_digitRun.allMatches(number).toList())) {
      final m? => int.parse(m.group(0)!),
      null => null,
    };
  } on FormatException catch (_) {
    // Suite de chiffres démesurée : pas d'année à y lire.
    return null;
  }
}

/// Numéro suivant celui du document précédent, ou `null` s'il n'y a pas de
/// précédent exploitable.
///
/// La **séquence** est la première suite de chiffres du numéro précédent ;
/// l'**année** est la dernière suite d'exactement quatre chiffres (1990 à
/// 2099) qui n'est pas la séquence. Si une année existe et diffère de celle de
/// [dateMs] (jour UTC), la séquence repart à 1 sur [yearStartWidth] chiffres
/// (`145/…/2026` → `0001/…/2027`) et l'année est remplacée ; sinon la séquence
/// augmente de 1. Le nombre de chiffres n'est alors gardé que si la séquence
/// commence par un zéro (`0150` → `0151`, `145` → `146`).
String? nextNumber(String? previous, int dateMs) {
  if (previous == null) return null;
  final runs = _digitRun.allMatches(previous).toList();
  if (runs.isEmpty) return null;
  final seq = runs.first;

  final year = _yearRun(runs);

  final dateYear = DateTime.fromMillisecondsSinceEpoch(
    dateMs,
    isUtc: true,
  ).year;
  final newYear = year != null && int.parse(year.group(0)!) != dateYear;

  final seqText = seq.group(0)!;
  final String nextText;
  if (newYear) {
    nextText = '1'.padLeft(yearStartWidth, '0');
  } else {
    final next = '${BigInt.parse(seqText) + BigInt.one}';
    nextText = seqText.startsWith('0')
        ? next.padLeft(seqText.length, '0')
        : next;
  }

  final out = StringBuffer(previous.substring(0, seq.start))
    ..write(nextText)
    ..write(
      previous.substring(seq.end, newYear ? year.start : previous.length),
    );
  if (newYear) {
    out
      ..write(dateYear)
      ..write(previous.substring(year.end));
  }
  return out.toString();
}

/// Modèle des factures et des reçus : `0146/DR-RTC-MALI/2026`. La suite passe à
/// cinq chiffres après 9999.
final _official = RegExp(r'^(\d{4}|[1-9]\d{4,})/DR-RTC-MALI/20\d{2}$');

String _officialNumber(BigInt sequence, int year) =>
    '${'$sequence'.padLeft(yearStartWidth, '0')}/DR-RTC-MALI/$year';

int _yearOf(int dateMs) =>
    DateTime.fromMillisecondsSinceEpoch(dateMs, isUtc: true).year;

/// Seule la facture suit le modèle, comme le reçu : il ne dit pas le type, et
/// une pro forma ou un devis porterait le numéro d'une facture.
bool usesOfficialNumber(DocType type) => type == DocType.invoice;

/// Vrai si [number], sans espace autour, suit exactement le modèle.
bool isOfficialNumber(String number) =>
    _official.hasMatch(number) && !number.startsWith('0000/');

/// Exemple du modèle, à l'année de [dateMs].
String officialNumberExample(int dateMs) =>
    _officialNumber(BigInt.from(146), _yearOf(dateMs));

/// Message à afficher, ou `null` si [number] suit le modèle ; [dateMs] donne
/// l'année de l'exemple.
String? officialNumberProblem(String number, int dateMs) =>
    isOfficialNumber(number)
    ? null
    : 'Le numéro doit suivre le modèle ${officialNumberExample(dateMs)} : '
          "quatre chiffres, /DR-RTC-MALI/, puis l'année.";

/// Suite de [previous] au modèle, même s'il est à un ancien format : séquence
/// et année s'y lisent comme dans [nextNumber]. `null` si rien n'est
/// exploitable : un numéro de départ se saisit, il ne s'invente pas.
String? nextOfficialNumber(String? previous, int dateMs) {
  if (previous == null) return null;
  final sequence = _digitRun.firstMatch(previous);
  if (sequence == null) return null;
  final dateYear = _yearOf(dateMs);
  final int? year;
  try {
    year = switch (_yearRun(_digitRun.allMatches(previous).toList())) {
      final m? => int.parse(m.group(0)!),
      null => null,
    };
  } on FormatException catch (_) {
    // Suite de chiffres démesurée.
    return null;
  }
  final next = _officialNumber(
    year != null && year != dateYear
        ? BigInt.one
        : BigInt.parse(sequence.group(0)!) + BigInt.one,
    dateYear,
  );
  return isOfficialNumber(next) ? next : null;
}

/// Forme comparable d'un numéro : espaces réduits, sans majuscules.
String normalizeNumber(String s) =>
    s.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();

/// Identifiants des documents dont le couple (type, numéro normalisé) apparaît
/// plus d'une fois, annulés compris. Un numéro vide n'est jamais un doublon.
Set<String> duplicateIds(List<Document> all) => _duplicates([
  for (final d in all) (id: d.id, series: d.type.code, number: d.number),
]);

/// Identifiants des reçus dont le numéro normalisé apparaît plus d'une fois,
/// annulés compris. Un numéro vide n'est jamais un doublon.
Set<String> duplicateReceiptIds(List<Receipt> all) => _duplicates([
  for (final r in all) (id: r.id, series: 'receipt', number: r.number),
]);

Set<String> _duplicates(List<({String id, String series, String number})> all) {
  final groups = <String, List<String>>{};
  for (final e in all) {
    final n = normalizeNumber(e.number);
    if (n.isEmpty) continue;
    groups.putIfAbsent('${e.series}|$n', () => []).add(e.id);
  }
  return {
    for (final ids in groups.values)
      if (ids.length > 1) ...ids,
  };
}

/// Numéro du document de ce type **créé en dernier** (selon `createdAt`, un
/// `createdAt` nul étant le plus ancien), annulés compris ; `null` s'il n'y en
/// a pas.
String? previousNumberOf(DocType type, List<Document> all) {
  Document? best;
  for (final d in all) {
    if (d.type != type) continue;
    if (best == null || _isAfter(d, best)) best = d;
  }
  return best?.number;
}

bool _isAfter(Document a, Document b) {
  final ta = a.createdAt?.millisecondsSinceEpoch ?? -1 << 62;
  final tb = b.createdAt?.millisecondsSinceEpoch ?? -1 << 62;
  if (ta != tb) return ta > tb;
  return a.id.compareTo(b.id) > 0;
}
