import 'document.dart';
import 'money.dart';

const _units = [
  'zéro',
  'un',
  'deux',
  'trois',
  'quatre',
  'cinq',
  'six',
  'sept',
  'huit',
  'neuf',
  'dix',
  'onze',
  'douze',
  'treize',
  'quatorze',
  'quinze',
  'seize',
  'dix-sept',
  'dix-huit',
  'dix-neuf',
];
const _tens = ['', '', 'vingt', 'trente', 'quarante', 'cinquante', 'soixante'];

/// 0 à 99. [isFinal] : « quatre-vingts » prend un s seulement s'il termine le
/// nombre.
String _below100(int n, {required bool isFinal}) {
  if (n < 20) return _units[n];
  if (n < 70) {
    final t = _tens[n ~/ 10];
    final u = n % 10;
    if (u == 0) return t;
    return u == 1 ? '$t et un' : '$t-${_units[u]}';
  }
  if (n < 80) {
    return n == 71 ? 'soixante et onze' : 'soixante-${_units[n - 60]}';
  }
  if (n == 80) return isFinal ? 'quatre-vingts' : 'quatre-vingt';
  return 'quatre-vingt-${_units[n - 80]}';
}

/// 0 à 999. « cent » prend un s s'il est multiplié et termine le nombre.
String _below1000(int n, {required bool isFinal}) {
  final h = n ~/ 100;
  final r = n % 100;
  final parts = <String>[];
  if (h > 0) {
    parts.add(
      h == 1 ? 'cent' : '${_units[h]} cent${r == 0 && isFinal ? 's' : ''}',
    );
  }
  if (r > 0) parts.add(_below100(r, isFinal: isFinal));
  return parts.join(' ');
}

/// Entier positif en toutes lettres (traits d'union classiques,
/// « quatre-vingts », « deux cents »).
String numberToFrench(int n) {
  if (n < 0) throw ArgumentError.value(n, 'n', 'doit être positif');
  if (n == 0) return 'zéro';
  final billions = n ~/ 1000000000;
  final millions = (n ~/ 1000000) % 1000;
  final thousands = (n ~/ 1000) % 1000;
  final rest = n % 1000;
  final parts = <String>[];
  if (billions > 0) {
    parts.add(
      '${_below1000(billions, isFinal: true)} '
      'milliard${billions > 1 ? 's' : ''}',
    );
  }
  if (millions > 0) {
    parts.add(
      '${_below1000(millions, isFinal: true)} '
      'million${millions > 1 ? 's' : ''}',
    );
  }
  if (thousands > 0) {
    parts.add(
      thousands == 1
          ? 'mille'
          : '${_below1000(thousands, isFinal: false)} mille',
    );
  }
  if (rest > 0) parts.add(_below1000(rest, isFinal: true));
  return parts.join(' ');
}

/// 749500 (USD) → « sept mille quatre cent quatre-vingt-quinze dollars
/// américains ».
String amountInWords(int cents, Currency currency) {
  final whole = cents ~/ 100;
  final frac = cents % 100;
  final (major, majorPl, minor, minorPl) = switch (currency) {
    Currency.usd => ('dollar américain', 'dollars américains', 'cent', 'cents'),
    Currency.cdf => (
      'franc congolais',
      'francs congolais',
      'centime',
      'centimes',
    ),
  };
  final fracText = '${numberToFrench(frac)} ${frac > 1 ? minorPl : minor}';
  if (whole == 0 && frac > 0) return fracText;
  final roundMillions = whole >= 1000000 && whole % 1000000 == 0;
  final name = whole > 1 ? majorPl : major;
  final b = StringBuffer(numberToFrench(whole))
    ..write(roundMillions ? ' de $name' : ' $name');
  if (frac > 0) b.write(' et $fracText');
  return b.toString();
}

/// Somme en toutes lettres d'un reçu, comme une phrase : « Cent quatre-vingts
/// dollars américains. ».
String amountWordsLine(int cents, Currency currency) {
  final words = amountInWords(cents, currency);
  return '${words[0].toUpperCase()}${words.substring(1)}.';
}

/// Phrase affichée sous le tableau.
String amountInWordsSentence(DocType type, int totalCents, Currency currency) {
  final what = switch (type) {
    DocType.proforma => 'Arrêtée la présente facture pro forma',
    DocType.quote => 'Arrêté le présent état de besoin',
    DocType.invoice => 'Arrêtée la présente facture',
  };
  return '$what à la somme de ${amountInWords(totalCents, currency)}.';
}
