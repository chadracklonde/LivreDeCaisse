/// Quantité la plus grande qu'on saisisse : 99 999 999,99 (en centièmes).
const int maxQuantityHundredths = 9999999999;

/// Longueur maximale de l'unité (la même que celle des règles).
const int _maxUnit = 20;

final _number = RegExp(r'^(\d{1,3}(?: \d{3})+|\d+)?(?:[.,](\d*))?');

/// Résultat de la lecture d'une saisie, ou une erreur en français.
({int? qty, String unit, String? error}) _read(String input) {
  final text = input.trim().replaceAll(RegExp(r'[\u00a0\u202f]'), ' ');
  const bad = 'Quantité invalide. Exemples : 12, 2,5 m, 150 kg.';
  if (text.isEmpty) {
    return (qty: null, unit: '', error: 'Saisissez la quantité.');
  }
  if (RegExp(r'^[-−]\s*\d').hasMatch(text)) {
    return (
      qty: null,
      unit: '',
      error: 'La quantité doit être supérieure à zéro.',
    );
  }
  final m = _number.firstMatch(text)!;
  final whole = m.group(1);
  final frac = m.group(2);
  if (whole == null && (frac == null || frac.isEmpty)) {
    return (qty: null, unit: '', error: bad);
  }
  if (frac != null && frac.isEmpty) return (qty: null, unit: '', error: bad);
  if (frac != null && frac.length > 2) {
    return (qty: null, unit: '', error: 'Deux décimales au maximum.');
  }
  final rest = text.substring(m.end).trim().replaceAll(RegExp(r'\s+'), ' ');
  if (rest.isNotEmpty && RegExp(r'^[\d.,+\-−]').hasMatch(rest)) {
    return (qty: null, unit: '', error: bad);
  }
  final hundredths =
      BigInt.parse((whole ?? '0').replaceAll(' ', '')) * BigInt.from(100) +
      BigInt.parse((frac ?? '').padRight(2, '0'));
  if (hundredths == BigInt.zero) {
    return (
      qty: null,
      unit: '',
      error: 'La quantité doit être supérieure à zéro.',
    );
  }
  if (hundredths > BigInt.from(maxQuantityHundredths)) {
    return (
      qty: null,
      unit: '',
      error: 'La quantité est trop grande (99 999 999,99 au plus).',
    );
  }
  if (rest.length > _maxUnit) {
    return (
      qty: null,
      unit: '',
      error: "L'unité ne peut pas dépasser 20 caractères.",
    );
  }
  return (qty: hundredths.toInt(), unit: rest, error: null);
}

/// Lit une quantité saisie : un nombre positif (virgule ou point, deux
/// décimales au plus, espace entre les milliers) suivi d'une unité facultative.
/// `150 kg` → 15000 et `kg`, `2,5 m` → 250 et `m`, `2.5` → 250 sans unité.
///
/// `null` si la saisie est vide, nulle, négative, illisible, avec plus de deux
/// décimales (rien n'est arrondi), au-dessus de 99 999 999,99 ou si l'unité
/// dépasse 20 caractères. Aucun calcul en virgule flottante.
({int qtyHundredths, String unit})? parseQuantity(String input) {
  final r = _read(input);
  final q = r.qty;
  return q == null ? null : (qtyHundredths: q, unit: r.unit);
}

/// Raison pour laquelle [input] n'est pas une quantité, ou `null` si elle l'est.
String? quantityError(String input) => _read(input).error;

/// Quantité telle qu'on la saisit : `250` et `m` → `2,5 m`, `15000` → `150`.
String formatQuantity(int hundredths, String unit) {
  final frac = (hundredths % 100)
      .toString()
      .padLeft(2, '0')
      .replaceFirst(RegExp(r'0+$'), '');
  final number = '${hundredths ~/ 100}${frac.isEmpty ? '' : ',$frac'}';
  final u = unit.trim();
  return u.isEmpty ? number : '$number $u';
}
