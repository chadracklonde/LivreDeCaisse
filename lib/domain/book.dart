import 'member.dart';
import 'money.dart';

/// Nature d'un livre de caisse.
enum BookType {
  caisseBanque('Caisse / Banque'),
  reserveEpargne('Réserve / Épargne'),
  caisseEspeces('Caisse espèces'),
  capitalProjets('Capital / Projets');

  const BookType(this.labelFr);

  final String labelFr;
}

/// Livre de caisse. Les montants sont des centimes entiers ; le solde est
/// tenu sur le livre et mis à jour avec chaque opération.
class Book {
  const Book({
    required this.id,
    required this.name,
    required this.type,
    required this.color,
    required this.archived,
    required this.openingUsdCents,
    required this.openingCdfCents,
    required this.balanceUsdCents,
    required this.balanceCdfCents,
    required this.createdAt,
    this.lastOpId,
  });

  final String id, name;
  final BookType type;

  /// Couleur ARVB.
  final int color;
  final bool archived;
  final int openingUsdCents, openingCdfCents;
  final int balanceUsdCents, balanceCdfCents;
  final DateTime createdAt;

  /// Dernière opération qui a bougé le solde ; `null` avant la première. Lu
  /// seulement : chaque opération l'écrit elle-même avec son mouvement.
  final String? lastOpId;

  /// Document de création : le solde vaut l'ouverture et `lastOpId` est absent.
  Map<String, Object?> toCreateMap({required String lastAuditId}) => {
    'name': name,
    'type': type.name,
    'color': color,
    'archived': archived,
    'openingUsdCents': openingUsdCents,
    'openingCdfCents': openingCdfCents,
    'balanceUsdCents': openingUsdCents,
    'balanceCdfCents': openingCdfCents,
    'createdAt': dateToMs(createdAt),
    'lastAuditId': lastAuditId,
  };

  /// Les clés inconnues (dont `lastAuditId`) sont ignorées.
  factory Book.fromMap(String id, Map<String, Object?> map) => Book(
    id: id,
    name: map['name'] as String,
    type: BookType.values.byName(map['type'] as String),
    color: map['color'] as int,
    archived: map['archived'] as bool,
    openingUsdCents: map['openingUsdCents'] as int,
    openingCdfCents: map['openingCdfCents'] as int,
    balanceUsdCents: map['balanceUsdCents'] as int,
    balanceCdfCents: map['balanceCdfCents'] as int,
    createdAt: dateFromMs(map['createdAt'])!,
    lastOpId: map['lastOpId'] as String?,
  );

  int balanceIn(Currency c) =>
      c == Currency.usd ? balanceUsdCents : balanceCdfCents;
}
