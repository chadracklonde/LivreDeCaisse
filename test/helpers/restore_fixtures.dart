import 'package:livre_de_caisse/domain/backup.dart';

/// Livre sauvegardé, fermé à 5 $ et 7 000 FC par défaut.
Map<String, Object?> savedBook({
  String name = 'Caisse',
  int openingUsd = 500,
  int openingCdf = 700000,
  int? usd,
  int? cdf,
}) => {
  'name': name,
  'type': 'caisseEspeces',
  'color': 0xFF1565C0,
  'archived': false,
  'openingUsdCents': openingUsd,
  'openingCdfCents': openingCdf,
  'balanceUsdCents': usd ?? openingUsd,
  'balanceCdfCents': cdf ?? openingCdf,
  'createdAt': 1700000000000,
  'lastAuditId': 'a0',
  'lastOpId': 'o9',
};

/// Opération sauvegardée ; un change va du dollar au franc.
Map<String, Object?> savedOp({
  String kind = 'in',
  String title = 'Don fictif',
  int cents = 10000,
  int day = 1,
  int createdAt = 1700000000000,
  String note = '',
  Map<String, Object?> over = const {},
}) => {
  'kind': kind,
  'title': title,
  'currency': kind == 'exchange' ? 'USD' : 'CDF',
  'amountCents': cents,
  'rateX100': 280000,
  'date': DateTime.utc(2026, 11, day).millisecondsSinceEpoch,
  'categoryId': 'autre',
  'note': note,
  'status': 'active',
  'createdByUid': 'bo',
  'createdByName': 'Bo Fictif',
  'createdAt': createdAt,
  'createdAsInterim': false,
  'updatedAt': null,
  'lastAuditId': null,
  'hasAttachment': false,
  'rev': 1,
  'transferId': null,
  'paymentId': null,
  'toCurrency': kind == 'exchange' ? 'CDF' : null,
  'toAmountCents': kind == 'exchange' ? cents * 2800 : null,
  ...over,
};

/// Copie du 24 décembre 2026. [operations] : `livre/opération` → données.
Backup savedCopy({
  Map<String, Map<String, Object?>>? books,
  Map<String, Map<String, Object?>> operations = const {},
  Map<String, Map<String, Object?>> others = const {},
}) {
  final collections = <String, List<BackupDoc>>{
    for (final name in [...backupCollections, ...backupBookCollections])
      name: [],
  };
  (books ?? {'b1': savedBook()}).forEach(
    (id, data) => collections['books']!.add((path: 'books/$id', data: data)),
  );
  operations.forEach((key, data) {
    final [book, id] = key.split('/');
    collections['operations']!.add((
      path: 'books/$book/operations/$id',
      data: data,
    ));
  });
  others.forEach(
    (path, data) =>
        collections[path.split('/').first]!.add((path: path, data: data)),
  );
  return Backup(
    at: DateTime(2026, 12, 24, 10, 5),
    byName: 'Awa Essai',
    withPhotos: false,
    collections: collections,
  );
}
