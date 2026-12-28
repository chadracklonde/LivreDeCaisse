import 'book.dart';
import 'money.dart';
import 'strict_reader.dart';

/// Seuils sous lesquels le solde d'un livre est signalé
/// (`alertSettings/{livre}`), en centimes ; `null` : pas d'alerte dans cette
/// devise.
class BookThresholds {
  const BookThresholds({
    required this.bookId,
    this.lowUsdCents,
    this.lowCdfCents,
  });

  final String bookId;
  final int? lowUsdCents, lowCdfCents;

  int? lowIn(Currency c) => c == Currency.usd ? lowUsdCents : lowCdfCents;

  /// Document Firestore (sans `bookId`, porté par le chemin). Il garde son
  /// dernier auteur : les seuils n'écrivent pas au journal.
  Map<String, Object?> toMap({
    required String updatedByUid,
    required String updatedByName,
    required int updatedAt,
  }) => {
    'lowUsdCents': lowUsdCents,
    'lowCdfCents': lowCdfCents,
    'updatedByUid': updatedByUid,
    'updatedByName': updatedByName,
    'updatedAt': updatedAt,
  };

  /// Lecture stricte : clé inconnue, type inattendu ou auteur manquant lèvent un
  /// [ArgumentError]. Une devise absente n'a jamais eu de seuil : chacune
  /// s'écrit seule.
  factory BookThresholds.fromMap(String bookId, Map<String, Object?> map) {
    final r = StrictReader(map, 'seuils');
    int? low(String key) => map.containsKey(key) ? r.read<int?>(key) : null;
    final thresholds = BookThresholds(
      bookId: bookId,
      lowUsdCents: low('lowUsdCents'),
      lowCdfCents: low('lowCdfCents'),
    );
    r
      ..read<String>('updatedByUid')
      ..read<String>('updatedByName')
      ..read<int>('updatedAt')
      ..done();
    return thresholds;
  }
}

/// Devises dont le solde de [b] est passé sous son seuil ; au seuil exact, rien.
/// Un livre archivé n'alerte jamais. [t] nul : seuils inconnus ou jamais fixés.
List<Currency> lowBalances(Book b, BookThresholds? t) => [
  if (!b.archived && t != null)
    for (final c in Currency.values)
      if (t.lowIn(c) case final low? when b.balanceIn(c) < low) c,
];
