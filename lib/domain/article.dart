import 'money.dart';

/// Article du répertoire (`workspaces/{ws}/articles/{id}`). L'unité est
/// toujours un texte, vide si absente (jamais `null`).
class Article {
  const Article({
    required this.id,
    required this.designation,
    this.unit = '',
    required this.unitPriceCents,
    required this.currency,
  });

  final String id, designation, unit;
  final int unitPriceCents;
  final Currency currency;

  /// Document Firestore (sans `id`, porté par le chemin).
  Map<String, Object?> toMap() => {
    'designation': designation,
    'unit': unit,
    'unitPriceCents': unitPriceCents,
    'currency': currency.code,
  };

  /// Lecture stricte : tout écart lève un [ArgumentError].
  factory Article.fromMap(String id, Map<String, Object?> map) {
    const keys = {'designation', 'unit', 'unitPriceCents', 'currency'};
    for (final k in map.keys) {
      if (!keys.contains(k)) {
        throw ArgumentError.value(map[k], k, 'article : clé inconnue');
      }
    }
    final designation = map['designation'], unit = map['unit'];
    final price = map['unitPriceCents'], currency = map['currency'];
    if (designation is! String) {
      throw ArgumentError.value(designation, 'designation', 'texte attendu');
    }
    if (unit is! String) {
      throw ArgumentError.value(unit, 'unit', 'texte attendu');
    }
    if (price is! int) {
      throw ArgumentError.value(price, 'unitPriceCents', 'entier attendu');
    }
    if (currency is! String) {
      throw ArgumentError.value(currency, 'currency', 'texte attendu');
    }
    return Article(
      id: id,
      designation: designation,
      unit: unit,
      unitPriceCents: price,
      currency: Currency.fromCode(currency),
    );
  }
}
