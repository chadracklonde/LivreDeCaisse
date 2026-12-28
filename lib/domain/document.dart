import 'document_math.dart';
import 'member.dart';
import 'money.dart';

/// Sorte de document ; le code est celui stocké dans Firestore.
enum DocType {
  invoice('invoice'),
  proforma('proforma'),
  quote('quote');

  const DocType(this.code);

  final String code;

  static DocType fromCode(String code) => values.firstWhere(
    (t) => t.code == code,
    orElse: () => throw ArgumentError.value(code, 'code', 'Type inconnu'),
  );

  String get label => switch (this) {
    DocType.invoice => 'Facture',
    DocType.proforma => 'Facture pro forma',
    DocType.quote => 'Devis',
  };

  /// Statuts permis pour ce type (l'annulation est permise à tous). Une facture
  /// ne porte pas son règlement : il se calcule à partir de ses paiements.
  List<DocStatus> get statuses => switch (this) {
    DocType.invoice => const [DocStatus.pending, DocStatus.cancelled],
    DocType.proforma || DocType.quote => const [
      DocStatus.sent,
      DocStatus.accepted,
      DocStatus.cancelled,
    ],
  };
}

enum DocStatus {
  pending('pending'),
  sent('sent'),
  accepted('accepted'),
  cancelled('cancelled');

  const DocStatus(this.code);

  final String code;

  static DocStatus fromCode(String code) => values.firstWhere(
    (s) => s.code == code,
    orElse: () => throw ArgumentError.value(code, 'code', 'Statut inconnu'),
  );

  /// Libellé accordé : féminin pour les factures et les pro forma, masculin
  /// pour les devis.
  String labelFor(DocType type) {
    final masculine = type == DocType.quote;
    return switch (this) {
      DocStatus.pending => 'En attente',
      DocStatus.sent => masculine ? 'Envoyé' : 'Envoyée',
      DocStatus.accepted => masculine ? 'Accepté' : 'Acceptée',
      DocStatus.cancelled => masculine ? 'Annulé' : 'Annulée',
    };
  }

  /// Statut atteint par la bascule manuelle d'un devis ou d'une pro forma ;
  /// `null` pour une facture et pour un document annulé.
  DocStatus? get toggled => switch (this) {
    DocStatus.sent => DocStatus.accepted,
    DocStatus.accepted => DocStatus.sent,
    DocStatus.pending || DocStatus.cancelled => null,
  };
}

// Lecture stricte : tout écart lève un ArgumentError (cf. Operation.fromMap).

Never _bad(String key, Object? value, String why) =>
    throw ArgumentError.value(value, key, why);

void _only(Map<String, Object?> map, Set<String> keys, String what) {
  for (final k in map.keys) {
    if (!keys.contains(k)) _bad(k, map[k], '$what : clé inconnue');
  }
}

int _int(Map<String, Object?> map, String key) {
  final v = map[key];
  return v is int ? v : _bad(key, v, 'entier attendu');
}

int? _intOrNull(Map<String, Object?> map, String key) {
  final v = map[key];
  return v == null || v is int ? v as int? : _bad(key, v, 'entier attendu');
}

String _str(Map<String, Object?> map, String key) {
  final v = map[key];
  return v is String ? v : _bad(key, v, 'texte attendu');
}

/// Condition d'un document écrit avant que les trois existent : clé absente,
/// donc vide. Une clé présente doit porter un texte.
String _condition(Map<String, Object?> map, String key) =>
    map.containsKey(key) ? _str(map, key) : '';

String? _strOrNull(Map<String, Object?> map, String key) {
  final v = map[key];
  return v == null || v is String
      ? v as String?
      : _bad(key, v, 'texte attendu');
}

bool _bool(Map<String, Object?> map, String key) {
  final v = map[key];
  return v is bool ? v : _bad(key, v, 'booléen attendu');
}

List<Map<String, Object?>> _maps(Map<String, Object?> map, String key) {
  final v = map[key];
  if (v is! List) _bad(key, v, 'liste attendue');
  return [
    for (final e in v)
      e is Map ? Map<String, Object?>.from(e) : _bad(key, e, 'objet attendu'),
  ];
}

/// Une ligne d'un document : quantité en centièmes, prix en centimes.
class DocLine {
  const DocLine({
    required this.qtyHundredths,
    this.unit = '',
    required this.designation,
    required this.unitPriceCents,
  });

  final int qtyHundredths, unitPriceCents;
  final String unit, designation;

  int get totalCents => lineTotalCents(qtyHundredths, unitPriceCents);

  Map<String, Object?> toMap() => {
    'qtyHundredths': qtyHundredths,
    'unit': unit,
    'designation': designation,
    'unitPriceCents': unitPriceCents,
  };

  factory DocLine.fromMap(Map<String, Object?> map) {
    _only(map, const {
      'qtyHundredths',
      'unit',
      'designation',
      'unitPriceCents',
    }, 'ligne');
    return DocLine(
      qtyHundredths: _int(map, 'qtyHundredths'),
      unit: _str(map, 'unit'),
      designation: _str(map, 'designation'),
      unitPriceCents: _int(map, 'unitPriceCents'),
    );
  }
}

/// Rubrique d'un devis (A, B, … Z) : un nom et ses articles.
class QuoteSection {
  const QuoteSection({required this.name, required this.items});

  final String name;
  final List<DocLine> items;

  int get subtotalCents => items.fold(0, (sum, l) => sum + l.totalCents);

  Map<String, Object?> toMap() => {
    'name': name,
    'items': [for (final l in items) l.toMap()],
  };

  factory QuoteSection.fromMap(Map<String, Object?> map) {
    _only(map, const {'name', 'items'}, 'rubrique');
    return QuoteSection(
      name: _str(map, 'name'),
      items: [for (final m in _maps(map, 'items')) DocLine.fromMap(m)],
    );
  }
}

const Object _unset = Object();

/// Facture, facture pro forma ou devis. Les montants sont en centimes ;
/// [totalCents] est recalculé par `computedTotalCents` et contrôlé par
/// `validate`.
class Document {
  const Document({
    required this.id,
    required this.type,
    required this.number,
    required this.dateMs,
    required this.currency,
    required this.clientId,
    required this.clientName,
    required this.lines,
    required this.sections,
    required this.title,
    required this.subject,
    required this.intro,
    required this.validUntilMs,
    required this.dueMs,
    required this.discountCents,
    required this.showWords,
    required this.footnote,
    this.deposit = '',
    this.delay = '',
    this.warranty = '',
    required this.sourceDocId,
    required this.status,
    required this.totalCents,
    required this.createdByUid,
    required this.createdByName,
    required this.createdAsInterim,
    required this.createdAt,
    required this.updatedAt,
    required this.lastAuditId,
    required this.rev,
  });

  final String id, number, clientName, title, subject, intro, footnote;

  /// Conditions écrites, facultatives : acompte demandé, délai d'exécution et
  /// garantie. L'acompte n'est pas un paiement.
  final String deposit, delay, warranty;
  final String createdByUid, createdByName;
  final DocType type;
  final DocStatus status;
  final Currency currency;

  /// Jour du document, à minuit UTC, en millisecondes.
  final int dateMs;
  final int discountCents, totalCents, rev;
  final int? validUntilMs;

  /// Échéance facultative d'une facture, à minuit UTC ; jamais avant [dateMs].
  final int? dueMs;
  final String? clientId, sourceDocId, lastAuditId;
  final List<DocLine> lines;
  final List<QuoteSection> sections;
  final bool showWords, createdAsInterim;
  final DateTime? createdAt, updatedAt;

  Document copyWith({
    String? number,
    int? dateMs,
    Currency? currency,
    Object? clientId = _unset,
    String? clientName,
    List<DocLine>? lines,
    List<QuoteSection>? sections,
    String? title,
    String? subject,
    String? intro,
    Object? validUntilMs = _unset,
    Object? dueMs = _unset,
    int? discountCents,
    bool? showWords,
    String? footnote,
    String? deposit,
    String? delay,
    String? warranty,
    Object? sourceDocId = _unset,
    DocStatus? status,
    int? totalCents,
    Object? createdAt = _unset,
    Object? updatedAt = _unset,
    Object? lastAuditId = _unset,
    int? rev,
  }) => Document(
    id: id,
    type: type,
    number: number ?? this.number,
    dateMs: dateMs ?? this.dateMs,
    currency: currency ?? this.currency,
    clientId: identical(clientId, _unset) ? this.clientId : clientId as String?,
    clientName: clientName ?? this.clientName,
    lines: lines ?? this.lines,
    sections: sections ?? this.sections,
    title: title ?? this.title,
    subject: subject ?? this.subject,
    intro: intro ?? this.intro,
    validUntilMs: identical(validUntilMs, _unset)
        ? this.validUntilMs
        : validUntilMs as int?,
    dueMs: identical(dueMs, _unset) ? this.dueMs : dueMs as int?,
    discountCents: discountCents ?? this.discountCents,
    showWords: showWords ?? this.showWords,
    footnote: footnote ?? this.footnote,
    deposit: deposit ?? this.deposit,
    delay: delay ?? this.delay,
    warranty: warranty ?? this.warranty,
    sourceDocId: identical(sourceDocId, _unset)
        ? this.sourceDocId
        : sourceDocId as String?,
    status: status ?? this.status,
    totalCents: totalCents ?? this.totalCents,
    createdByUid: createdByUid,
    createdByName: createdByName,
    createdAsInterim: createdAsInterim,
    createdAt: identical(createdAt, _unset)
        ? this.createdAt
        : createdAt as DateTime?,
    updatedAt: identical(updatedAt, _unset)
        ? this.updatedAt
        : updatedAt as DateTime?,
    lastAuditId: identical(lastAuditId, _unset)
        ? this.lastAuditId
        : lastAuditId as String?,
    rev: rev ?? this.rev,
  );

  /// Document Firestore (sans `id`, porté par le chemin). Comme
  /// `Operation.toMap`, `createdAt` et `updatedAt` y sont des millisecondes
  /// de l'horloge de l'appareil, posées par le dépôt à l'écriture.
  Map<String, Object?> toMap() => {
    'type': type.code,
    'number': number,
    'dateMs': dateMs,
    'currency': currency.code,
    'clientId': clientId,
    'clientName': clientName,
    'lines': [for (final l in lines) l.toMap()],
    'sections': [for (final s in sections) s.toMap()],
    'title': title,
    'subject': subject,
    'intro': intro,
    'validUntilMs': validUntilMs,
    'dueMs': dueMs,
    'discountCents': discountCents,
    'showWords': showWords,
    'footnote': footnote,
    'deposit': deposit,
    'delay': delay,
    'warranty': warranty,
    'sourceDocId': sourceDocId,
    'status': status.code,
    'totalCents': totalCents,
    'createdByUid': createdByUid,
    'createdByName': createdByName,
    'createdAsInterim': createdAsInterim,
    'createdAt': dateToMs(createdAt),
    'updatedAt': dateToMs(updatedAt),
    'lastAuditId': lastAuditId,
    'rev': rev,
  };

  static const _keys = {
    'type',
    'number',
    'dateMs',
    'currency',
    'clientId',
    'clientName',
    'lines',
    'sections',
    'title',
    'subject',
    'intro',
    'validUntilMs',
    'dueMs',
    'discountCents',
    'showWords',
    'footnote',
    'deposit',
    'delay',
    'warranty',
    'sourceDocId',
    'status',
    'totalCents',
    'createdByUid',
    'createdByName',
    'createdAsInterim',
    'createdAt',
    'updatedAt',
    'lastAuditId',
    'rev',
  };

  factory Document.fromMap(String id, Map<String, Object?> map) {
    _only(map, _keys, 'document');
    return Document(
      id: id,
      type: DocType.fromCode(_str(map, 'type')),
      number: _str(map, 'number'),
      dateMs: _int(map, 'dateMs'),
      currency: Currency.fromCode(_str(map, 'currency')),
      clientId: _strOrNull(map, 'clientId'),
      clientName: _str(map, 'clientName'),
      lines: [for (final m in _maps(map, 'lines')) DocLine.fromMap(m)],
      sections: [
        for (final m in _maps(map, 'sections')) QuoteSection.fromMap(m),
      ],
      title: _str(map, 'title'),
      subject: _str(map, 'subject'),
      intro: _str(map, 'intro'),
      validUntilMs: _intOrNull(map, 'validUntilMs'),
      dueMs: _intOrNull(map, 'dueMs'),
      discountCents: _int(map, 'discountCents'),
      showWords: _bool(map, 'showWords'),
      footnote: _str(map, 'footnote'),
      deposit: _condition(map, 'deposit'),
      delay: _condition(map, 'delay'),
      warranty: _condition(map, 'warranty'),
      sourceDocId: _strOrNull(map, 'sourceDocId'),
      status: DocStatus.fromCode(_str(map, 'status')),
      totalCents: _int(map, 'totalCents'),
      createdByUid: _str(map, 'createdByUid'),
      createdByName: _str(map, 'createdByName'),
      createdAsInterim: _bool(map, 'createdAsInterim'),
      createdAt: dateFromMs(_intOrNull(map, 'createdAt')),
      updatedAt: dateFromMs(_intOrNull(map, 'updatedAt')),
      lastAuditId: _strOrNull(map, 'lastAuditId'),
      rev: _int(map, 'rev'),
    );
  }
}
