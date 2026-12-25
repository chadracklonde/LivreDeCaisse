import 'package:intl/intl.dart';

/// Montant maximal d'une opération, en centimes.
const int maxAmountCents = 100000000000;

/// Taux maximal : francs congolais pour 1 USD, multipliés par 100.
const int maxRateX100 = 10000000;

/// Devises gérées par l'application.
enum Currency {
  usd('USD', r'$'),
  cdf('CDF', 'FC');

  const Currency(this.code, this.symbol);

  /// Code stocké dans les documents (`'USD'` ou `'CDF'`).
  final String code;

  /// Symbole affiché après le montant.
  final String symbol;

  static Currency fromCode(String code) {
    for (final c in Currency.values) {
      if (c.code == code) return c;
    }
    throw ArgumentError.value(code, 'code', 'Devise inconnue');
  }
}

/// Division entière arrondie à la moitié supérieure (en valeur absolue).
BigInt _divRound(BigInt num, BigInt den) {
  final neg = num.isNegative;
  final n = num.abs();
  final q = (n * BigInt.two + den) ~/ (den * BigInt.two);
  return neg ? -q : q;
}

/// Convertit un montant en centimes d'une devise à l'autre.
///
/// [rateX100] : francs congolais pour 1 USD, multipliés par 100.
/// Calcul exact en `BigInt`, arrondi à la moitié supérieure.
int convertCents(
  int amountCents, {
  required Currency from,
  required Currency to,
  required int rateX100,
}) {
  if (from == to) return amountCents;
  final a = BigInt.from(amountCents);
  final r = BigInt.from(rateX100);
  final hundred = BigInt.from(100);
  final result = from == Currency.usd
      ? _divRound(a * r, hundred)
      : _divRound(a * hundred, r);
  return result.toInt();
}

/// Taux effectif d'un change : francs congolais pour 1 USD, multipliés par
/// 100 (comme `rateX100`), d'après le montant en dollars [usdCents] et celui en
/// francs [cdfCents]. Calcul exact en `BigInt`, arrondi à la moitié supérieure ;
/// `null` si l'un des montants n'est pas positif.
int? effectiveRateX100({required int usdCents, required int cdfCents}) {
  if (usdCents < 1 || cdfCents < 1) return null;
  return _divRound(
    BigInt.from(cdfCents) * BigInt.from(100),
    BigInt.from(usdCents),
  ).toInt();
}

/// Écart avec le taux du jour, en pour cent, au-delà duquel un encaissement est
/// signalé.
const int rateWarnPercent = 5;

/// Vrai si [rateX100] s'écarte de plus de [percent] % de [referenceX100]
/// (comparaison exacte sur des entiers).
bool differsByMoreThan(int rateX100, int referenceX100, int percent) =>
    BigInt.from(rateX100 - referenceX100).abs() * BigInt.from(100) >
    BigInt.from(referenceX100) * BigInt.from(percent);

/// Met un montant en forme (`1 250,50 $`, `2 800 000 FC`).
String formatMoney(int cents, Currency currency) {
  final neg = cents < 0;
  final abs = cents.abs();
  final whole = abs ~/ 100;
  final frac = abs % 100;
  final wholeText = NumberFormat('#,##0', 'fr').format(whole);
  final decimals = frac.toString().padLeft(2, '0');
  final showDecimals = currency == Currency.usd || frac != 0;
  final number = showDecimals ? '$wholeText,$decimals' : wholeText;
  return '${neg ? '-' : ''}$number ${currency.symbol}';
}

/// Lit un montant saisi (virgule ou point, espaces ignorés, deux décimales
/// au plus). Retourne les centimes, ou `null` si la saisie est invalide,
/// nulle, négative ou supérieure à [maxAmountCents].
int? parseAmount(String input, Currency currency) {
  final text = input.replaceAll(RegExp(r'\s'), '');
  final match = RegExp(r'^(\d+)(?:[.,](\d{1,2}))?$').firstMatch(text);
  if (match == null) return null;
  final whole = BigInt.parse(match.group(1)!);
  final frac = (match.group(2) ?? '').padRight(2, '0');
  final cents = whole * BigInt.from(100) + BigInt.parse(frac);
  if (cents < BigInt.one || cents > BigInt.from(maxAmountCents)) return null;
  return cents.toInt();
}

/// Lit un prix unitaire saisi (virgule ou point, espaces ignorés, deux
/// décimales au plus). Contrairement à [parseAmount], zéro est accepté.
/// `null` si la saisie est invalide ou dépasse [maxAmountCents].
int? parseUnitPrice(String input, Currency currency) {
  final text = input.replaceAll(RegExp(r'\s'), '');
  if (RegExp(r'^0+(?:[.,]0{1,2})?$').hasMatch(text)) return 0;
  return parseAmount(text, currency);
}

/// Montant tel qu'on le saisit, sans séparateur de milliers : `125050` →
/// `1250,50`, `1000` → `10`. Relisible par [parseUnitPrice] et [parseAmount].
String plainAmount(int cents) {
  final frac = cents % 100;
  final whole = '${cents ~/ 100}';
  return frac == 0 ? whole : '$whole,${frac.toString().padLeft(2, '0')}';
}

/// Vrai si la saisie est un nombre bien formé au-dessus de [maxAmountCents].
bool unitPriceTooHigh(String input) {
  final text = input.replaceAll(RegExp(r'\s'), '');
  final m = RegExp(r'^(\d+)(?:[.,](\d{1,2}))?$').firstMatch(text);
  if (m == null) return false;
  final cents =
      BigInt.parse(m.group(1)!) * BigInt.from(100) +
      BigInt.parse((m.group(2) ?? '').padRight(2, '0'));
  return cents > BigInt.from(maxAmountCents);
}

/// Additionne des soldes USD et CDF dans une seule devise.
int consolidateCents({
  required int usdCents,
  required int cdfCents,
  required Currency into,
  required int rateX100,
}) {
  final usd = convertCents(
    usdCents,
    from: Currency.usd,
    to: into,
    rateX100: rateX100,
  );
  final cdf = convertCents(
    cdfCents,
    from: Currency.cdf,
    to: into,
    rateX100: rateX100,
  );
  return usd + cdf;
}
