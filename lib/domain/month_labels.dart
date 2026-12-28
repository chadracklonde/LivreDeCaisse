/// Noms des mois, de janvier à décembre.
const monthNames = [
  'janvier',
  'février',
  'mars',
  'avril',
  'mai',
  'juin',
  'juillet',
  'août',
  'septembre',
  'octobre',
  'novembre',
  'décembre',
];

final _monthRe = RegExp(
  '\\b(${monthNames.join('|')})\\b(\\s+(\\d{4}))?',
  caseSensitive: false,
  unicode: true,
);

/// « Abonnement décembre 2026 » → « Abonnement janvier 2027 » (la majuscule
/// initiale est gardée ; sans année, seul le mois avance).
String nextMonthLabel(String text) => text.replaceAllMapped(_monthRe, (m) {
  final word = m.group(1)!;
  final idx = monthNames.indexOf(word.toLowerCase());
  var next = monthNames[(idx + 1) % 12];
  if (word[0] != word[0].toLowerCase()) {
    next = next[0].toUpperCase() + next.substring(1);
  }
  final year = m.group(3);
  if (year == null) return next;
  final newYear = idx == 11 ? int.parse(year) + 1 : int.parse(year);
  return '$next${m.group(2)!.replaceFirst(year, '$newYear')}';
});

/// Ajoute [n] mois à un jour (minuit UTC, en millisecondes) en ramenant le
/// jour au dernier jour du mois si besoin.
int addMonthsUtc(int dayMs, int n) {
  final d = DateTime.fromMillisecondsSinceEpoch(dayMs, isUtc: true);
  final total = d.year * 12 + (d.month - 1) + n;
  final y = total ~/ 12;
  final m = total % 12 + 1;
  final last = DateTime.utc(y, m + 1, 0).day;
  return DateTime.utc(y, m, d.day > last ? last : d.day).millisecondsSinceEpoch;
}
