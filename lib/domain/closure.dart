import 'member.dart';
import 'money.dart';
import 'permission.dart';
import 'role.dart';

/// État d'une clôture. Validée ou supprimée, elle ne change plus.
enum ClosureStatus { submitted, validated, deleted }

/// Nombre maximal de billets d'une même coupure.
const int maxBillCount = 100000;

/// Longueur maximale de la note.
const int maxClosureNoteLength = 500;

/// Coupures comptées dans la devise [c], de la plus grande à la plus petite.
List<int> denominations(Currency c) => switch (c) {
  Currency.usd => const [100, 50, 20, 10, 5, 1],
  Currency.cdf => const [20000, 10000, 5000, 1000, 500, 200, 100, 50],
};

/// Total en centimes d'un détail de billets (coupure → nombre).
int billsCents(Map<int, int> bills) =>
    bills.entries.fold(0, (sum, e) => sum + e.key * 100 * e.value);

/// Écart en toutes lettres : `+ 5,00 $ (excédent)`, `− 5,00 $ (manque)` ou
/// `aucun` ; le sens ne dépend jamais de la seule couleur.
String gapText(int cents, Currency c) {
  if (cents == 0) return 'aucun';
  final amount = formatMoney(cents.abs(), c);
  return cents > 0 ? '+\u00a0$amount (excédent)' : '−\u00a0$amount (manque)';
}

/// Clôture d'un livre : l'argent compté par une personne, à côté du solde
/// attendu à ce moment-là, puis validé par une autre. Elle ne change jamais le
/// solde du livre : un écart se corrige par une opération.
class Closure {
  const Closure({
    required this.id,
    required this.bookId,
    required this.expectedUsdCents,
    required this.expectedCdfCents,
    required this.countedUsdCents,
    required this.countedCdfCents,
    required this.billsUsd,
    required this.billsCdf,
    required this.note,
    required this.status,
    required this.submittedByUid,
    required this.submittedByName,
    required this.submittedAsInterim,
    required this.submittedAtMs,
    this.validatedByUid,
    this.validatedByName,
    this.validatedAtMs,
    this.validatedBalanceUsdCents,
    this.validatedBalanceCdfCents,
    this.lastAuditId,
    required this.rev,
  });

  final String id, bookId, note;

  /// Solde du livre affiché à la personne qui a compté.
  final int expectedUsdCents, expectedCdfCents;
  final int countedUsdCents, countedCdfCents;

  /// Coupure → nombre ; vide si seul le total a été saisi.
  final Map<int, int> billsUsd, billsCdf;
  final ClosureStatus status;

  final String submittedByUid, submittedByName;
  final bool submittedAsInterim;
  final int submittedAtMs;

  final String? validatedByUid, validatedByName;
  final int? validatedAtMs;

  /// Solde réel du livre au moment de la validation.
  final int? validatedBalanceUsdCents, validatedBalanceCdfCents;

  /// Entrée d'audit de la validation ou de la suppression.
  final String? lastAuditId;
  final int rev;

  /// Compté − attendu.
  int get gapUsdCents => countedUsdCents - expectedUsdCents;
  int get gapCdfCents => countedCdfCents - expectedCdfCents;

  int expectedIn(Currency c) =>
      c == Currency.usd ? expectedUsdCents : expectedCdfCents;
  int countedIn(Currency c) =>
      c == Currency.usd ? countedUsdCents : countedCdfCents;
  int gapIn(Currency c) => c == Currency.usd ? gapUsdCents : gapCdfCents;
  int? validatedBalanceIn(Currency c) =>
      c == Currency.usd ? validatedBalanceUsdCents : validatedBalanceCdfCents;
  Map<int, int> billsIn(Currency c) => c == Currency.usd ? billsUsd : billsCdf;

  /// Nomme la clôture dans un message : `Clôture : 95,00 $ et 200 FC comptés`.
  String get label =>
      'Clôture : ${formatMoney(countedUsdCents, Currency.usd)} et '
      '${formatMoney(countedCdfCents, Currency.cdf)} comptés';

  /// [by] peut-il encore supprimer cette clôture ? Mêmes conditions que les
  /// règles : Directeur ou Chargé des finances ayant le livre, non validée.
  bool deletableBy(Member by, DateTime now) =>
      status == ClosureStatus.submitted &&
      by.can(Permission.closingValidate, now) &&
      (by.role == Role.directeur || by.bookIds.contains(bookId));

  /// Comme [deletableBy], mais seul le Directeur valide ce qu'il a soumis.
  bool validatableBy(Member by, DateTime now) =>
      deletableBy(by, now) &&
      (by.role == Role.directeur || submittedByUid != by.uid);

  /// Document Firestore (sans `id` ni `bookId`, portés par le chemin).
  Map<String, Object?> toMap() => {
    'expectedUsdCents': expectedUsdCents,
    'expectedCdfCents': expectedCdfCents,
    'countedUsdCents': countedUsdCents,
    'countedCdfCents': countedCdfCents,
    'billsUsd': _billsToMap(billsUsd),
    'billsCdf': _billsToMap(billsCdf),
    'note': note,
    'status': status.name,
    'submittedByUid': submittedByUid,
    'submittedByName': submittedByName,
    'submittedAsInterim': submittedAsInterim,
    'submittedAtMs': submittedAtMs,
    'validatedByUid': validatedByUid,
    'validatedByName': validatedByName,
    'validatedAtMs': validatedAtMs,
    'validatedBalanceUsdCents': validatedBalanceUsdCents,
    'validatedBalanceCdfCents': validatedBalanceCdfCents,
    'lastAuditId': lastAuditId,
    'rev': rev,
  };

  /// Lève une erreur si le document est illisible (statut inconnu compris).
  factory Closure.fromMap(String bookId, String id, Map<String, Object?> map) =>
      Closure(
        id: id,
        bookId: bookId,
        expectedUsdCents: map['expectedUsdCents'] as int,
        expectedCdfCents: map['expectedCdfCents'] as int,
        countedUsdCents: map['countedUsdCents'] as int,
        countedCdfCents: map['countedCdfCents'] as int,
        billsUsd: _billsFromMap(map['billsUsd']),
        billsCdf: _billsFromMap(map['billsCdf']),
        note: map['note'] as String? ?? '',
        status: ClosureStatus.values.byName(map['status'] as String),
        submittedByUid: map['submittedByUid'] as String,
        submittedByName: map['submittedByName'] as String,
        submittedAsInterim: map['submittedAsInterim'] as bool,
        submittedAtMs: map['submittedAtMs'] as int,
        validatedByUid: map['validatedByUid'] as String?,
        validatedByName: map['validatedByName'] as String?,
        validatedAtMs: map['validatedAtMs'] as int?,
        validatedBalanceUsdCents: map['validatedBalanceUsdCents'] as int?,
        validatedBalanceCdfCents: map['validatedBalanceCdfCents'] as int?,
        lastAuditId: map['lastAuditId'] as String?,
        rev: map['rev'] as int,
      );

  /// Firestore n'accepte que des clés de texte.
  static Map<String, Object?> _billsToMap(Map<int, int> bills) => {
    for (final e in bills.entries) '${e.key}': e.value,
  };

  static Map<int, int> _billsFromMap(Object? map) => {
    for (final e in (map as Map).entries)
      int.parse(e.key as String): e.value as int,
  };
}
