import 'document.dart';

/// Suite de chiffres d'un numéro, avec sa position.
final _digitRun = RegExp(r'\d+');

/// Numéro suivant celui du document précédent, ou `null` s'il n'y a pas de
/// précédent exploitable.
///
/// La **séquence** est la première suite de chiffres du numéro précédent ;
/// l'**année** est la dernière suite d'exactement quatre chiffres (1990 à
/// 2099) qui n'est pas la séquence. Si une année existe et diffère de celle de
/// [dateMs] (jour UTC), la séquence repart à 1 et l'année est remplacée ;
/// sinon la séquence augmente de 1. Le nombre de chiffres n'est gardé que si
/// la séquence commence par un zéro (`0150` → `0151`, `145` → `146`).
String? nextNumber(String? previous, int dateMs) {
  if (previous == null) return null;
  final runs = _digitRun.allMatches(previous).toList();
  if (runs.isEmpty) return null;
  final seq = runs.first;

  Match? year;
  for (final m in runs.skip(1)) {
    final text = m.group(0)!;
    final value = int.parse(text);
    if (text.length == 4 && value >= 1990 && value <= 2099) year = m;
  }

  final dateYear = DateTime.fromMillisecondsSinceEpoch(
    dateMs,
    isUtc: true,
  ).year;
  final newYear = year != null && int.parse(year.group(0)!) != dateYear;

  final seqText = seq.group(0)!;
  final next = newYear ? BigInt.one : BigInt.parse(seqText) + BigInt.one;
  var nextText = next.toString();
  if (seqText.startsWith('0')) nextText = nextText.padLeft(seqText.length, '0');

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

/// Forme comparable d'un numéro : espaces réduits, sans majuscules.
String normalizeNumber(String s) =>
    s.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();

/// Identifiants des documents dont le couple (type, numéro normalisé) apparaît
/// plus d'une fois, annulés compris. Un numéro vide n'est jamais un doublon.
Set<String> duplicateIds(List<Document> all) {
  final groups = <String, List<String>>{};
  for (final d in all) {
    final n = normalizeNumber(d.number);
    if (n.isEmpty) continue;
    groups.putIfAbsent('${d.type.code}|$n', () => []).add(d.id);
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
