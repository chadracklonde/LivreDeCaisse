import 'member.dart';
import 'money.dart';

/// Sens d'une opération (`'in'` / `'out'` dans les documents).
enum OpKind {
  entree('in'),
  sortie('out');

  const OpKind(this.code);

  final String code;

  static OpKind fromCode(String code) => values.firstWhere(
    (k) => k.code == code,
    orElse: () => throw ArgumentError.value(code, 'code', 'Sens inconnu'),
  );
}

/// État d'une opération : une opération supprimée ne revient pas.
enum OpStatus { active, deleted }

class Operation {
  const Operation({
    required this.id,
    required this.bookId,
    required this.kind,
    required this.title,
    required this.currency,
    required this.amountCents,
    required this.rateX100,
    required this.date,
    required this.categoryId,
    required this.note,
    required this.status,
    required this.createdByUid,
    required this.createdByName,
    required this.createdAt,
    required this.createdAsInterim,
    required this.updatedAt,
    required this.lastAuditId,
    required this.hasAttachment,
    required this.rev,
  });

  final String id, bookId, title, categoryId, note;
  final String createdByUid, createdByName;
  final OpKind kind;
  final Currency currency;
  final int amountCents, rateX100, rev;

  /// Minuit local du jour choisi.
  final DateTime date;
  final OpStatus status;
  final DateTime createdAt;
  final bool createdAsInterim, hasAttachment;
  final DateTime? updatedAt;
  final String? lastAuditId;

  /// Document Firestore (sans `id` ni `bookId`, portés par le chemin).
  Map<String, Object?> toMap() => {
    'kind': kind.code,
    'title': title,
    'currency': currency.code,
    'amountCents': amountCents,
    'rateX100': rateX100,
    'date': dateToMs(date),
    'categoryId': categoryId,
    'note': note,
    'status': status.name,
    'createdByUid': createdByUid,
    'createdByName': createdByName,
    'createdAt': dateToMs(createdAt),
    'createdAsInterim': createdAsInterim,
    'updatedAt': dateToMs(updatedAt),
    'lastAuditId': lastAuditId,
    'hasAttachment': hasAttachment,
    'rev': rev,
  };

  factory Operation.fromMap(
    String bookId,
    String id,
    Map<String, Object?> map,
  ) => Operation(
    id: id,
    bookId: bookId,
    kind: OpKind.fromCode(map['kind'] as String),
    title: map['title'] as String,
    currency: Currency.fromCode(map['currency'] as String),
    amountCents: map['amountCents'] as int,
    rateX100: map['rateX100'] as int,
    date: dateFromMs(map['date'])!,
    categoryId: map['categoryId'] as String,
    note: map['note'] as String? ?? '',
    status: OpStatus.values.byName(map['status'] as String),
    createdByUid: map['createdByUid'] as String,
    createdByName: map['createdByName'] as String,
    createdAt: dateFromMs(map['createdAt'])!,
    createdAsInterim: map['createdAsInterim'] as bool,
    updatedAt: dateFromMs(map['updatedAt']),
    lastAuditId: map['lastAuditId'] as String?,
    hasAttachment: map['hasAttachment'] as bool,
    rev: map['rev'] as int,
  );

  /// Montant signé dans la devise [c] ; `0` pour l'autre devise ou si
  /// l'opération est supprimée.
  int effectCents(Currency c) {
    if (status == OpStatus.deleted || c != currency) return 0;
    return kind == OpKind.entree ? amountCents : -amountCents;
  }
}

/// Minuit local du jour de [d].
DateTime dayStart(DateTime d) => DateTime(d.year, d.month, d.day);

/// Bornes d'un mois (minuit local), `to` exclu.
({DateTime from, DateTime to}) monthRange(int year, int month) =>
    (from: DateTime(year, month, 1), to: DateTime(year, month + 1, 1));
