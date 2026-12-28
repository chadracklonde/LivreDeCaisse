import 'member.dart';
import 'money.dart';

/// Sorte d'une opération (`'in'`, `'out'` ou `'exchange'` dans les documents).
/// Un change USD↔CDF est une seule opération, à deux montants.
enum OpKind {
  entree('in'),
  sortie('out'),
  change('exchange');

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
    required this.transferId,
    this.paymentId,
    required this.toCurrency,
    required this.toAmountCents,
  });

  final String id, bookId, title, categoryId, note;
  final String createdByUid, createdByName;
  final OpKind kind;
  final Currency currency;
  final int amountCents, rateX100, rev;

  /// Jour du calendrier choisi, à minuit UTC : le même jour sur tous les
  /// appareils. Ne jamais lui appliquer `toLocal()`.
  final DateTime date;
  final OpStatus status;
  final DateTime createdAt;
  final bool createdAsInterim, hasAttachment;
  final DateTime? updatedAt;
  final String? lastAuditId;

  /// Transfert dont l'opération est une jambe ; `null` hors transfert.
  final String? transferId;

  /// Paiement de facture encaissé ou annulé par l'opération ; `null` sinon.
  final String? paymentId;

  /// Devise et montant reçus d'un change ([currency] et [amountCents] sont
  /// donnés) ; `null` hors change.
  final Currency? toCurrency;
  final int? toAmountCents;

  /// Un change se supprime mais ne se modifie pas ; une opération liée à un
  /// transfert ou à un paiement ne se modifie ni ne se supprime seule
  /// (`isOperationEdit`).
  bool get canEdit => canDelete && kind != OpKind.change;

  /// Déplacer supprime l'originale : ni change, ni opération liée.
  bool get canMove => canDelete && kind != OpKind.change;
  bool get canDelete =>
      status == OpStatus.active && transferId == null && paymentId == null;

  /// Montant sans signe ; pour un change, les deux : `10,00 $ → 28 000 FC`.
  String get amountText {
    final from = formatMoney(amountCents, currency);
    final to = toCurrency, toAmount = toAmountCents;
    return to == null || toAmount == null
        ? from
        : '$from → ${formatMoney(toAmount, to)}';
  }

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
    'transferId': transferId,
    'paymentId': paymentId,
    'toCurrency': toCurrency?.code,
    'toAmountCents': toAmountCents,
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
    transferId: map['transferId'] as String?,
    paymentId: map['paymentId'] as String?,
    toCurrency: switch (map['toCurrency']) {
      null => null,
      final code => Currency.fromCode(code as String),
    },
    toAmountCents: map['toAmountCents'] as int?,
  );

  /// Montant signé dans la devise [c] ; `0` pour une devise que l'opération
  /// ne touche pas, ou si elle est supprimée. Un change retire [amountCents]
  /// de [currency] et ajoute [toAmountCents] à [toCurrency].
  int effectCents(Currency c) {
    if (status == OpStatus.deleted) return 0;
    if (c == currency) {
      return kind == OpKind.entree ? amountCents : -amountCents;
    }
    return c == toCurrency ? toAmountCents ?? 0 : 0;
  }
}

/// Jour du calendrier de [d] (tel que [d] l'affiche), à minuit UTC.
DateTime dayStart(DateTime d) => DateTime.utc(d.year, d.month, d.day);

/// Le jour de l'instant [now] sur l'appareil, à minuit UTC en millisecondes,
/// comme les jours stockés.
int localToday(DateTime now) => dayStart(now.toLocal()).millisecondsSinceEpoch;

/// [hour] heures, à l'heure de l'appareil, le jour [dayMs] (minuit UTC). Le jour
/// du calendrier reste le même quel que soit le fuseau.
DateTime localTimeOn(int dayMs, int hour) {
  final day = DateTime.fromMillisecondsSinceEpoch(dayMs, isUtc: true);
  return DateTime(day.year, day.month, day.day, hour);
}

/// Jour d'une opération en français : `21/12/2026`.
String formatDay(DateTime day) {
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(day.day)}/${two(day.month)}/${day.year}';
}

String _kindLabel(OpKind kind) => switch (kind) {
  OpKind.entree => 'Entrée',
  OpKind.sortie => 'Sortie',
  OpKind.change => 'Change',
};

/// Nomme une opération dans un message : `Entrée « Loyer » de 120,00 $`.
/// Un change nomme ses deux montants (`toCurrency`, `toAmountCents`) :
/// `Change « T » de 10,00 $ → 28 000,00 FC`.
String operationLabel(
  OpKind kind,
  String title,
  int amountCents,
  Currency currency, {
  Currency? toCurrency,
  int? toAmountCents,
}) {
  final from = formatMoney(amountCents, currency);
  final amounts = toCurrency == null || toAmountCents == null
      ? from
      : '$from → ${formatMoney(toAmountCents, toCurrency)}';
  return '${_kindLabel(kind)} « $title » de $amounts';
}

/// Bornes d'un mois (minuit UTC), `to` exclu.
({DateTime from, DateTime to}) monthRange(int year, int month) =>
    (from: DateTime.utc(year, month), to: DateTime.utc(year, month + 1));
