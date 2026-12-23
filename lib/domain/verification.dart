import 'document.dart';
import 'money.dart';
import 'organization.dart';
import 'receipt.dart';
import 'strict_reader.dart';
import 'truncate.dart';

/// Adresse de la page publique ouverte par le code QR. Elle est imprimée sur
/// les papiers remis : ne plus la changer.
const verificationBaseUrl = 'https://livredecaissertcmali.web.app/v/';

/// Longueur maximale du signataire affiché.
const int maxSignerLength = 250;

/// Adresse de vérification du document ou du reçu [id].
String verificationUrl(String id) => '$verificationBaseUrl$id';

/// Ce que la fiche décrit ; le nom (`name`) est stocké dans Firestore. Pour un
/// document, c'est le code de son type.
enum VerificationKind { invoice, proforma, quote, receipt }

/// État public. `replaced` n'existe que pour un reçu annulé puis émis de
/// nouveau.
enum VerificationStatus { valid, cancelled, replaced }

/// Fiche publique d'un document ou d'un reçu, lisible sans connexion : une
/// copie de sa source, plus le signataire et le retrait.
class Verification {
  const Verification({
    required this.ws,
    required this.kind,
    required this.number,
    required this.dateMs,
    required this.currency,
    required this.amountCents,
    required this.client,
    required this.subject,
    required this.validUntilMs,
    required this.lines,
    required this.sections,
    required this.discountCents,
    required this.deposit,
    required this.delay,
    required this.warranty,
    required this.docNumber,
    required this.signer,
    required this.status,
    required this.replacedBy,
    required this.withdrawn,
    required this.withdrawAuditId,
    required this.rev,
  });

  final String ws, number, client, subject, deposit, delay, warranty;
  final VerificationKind kind;

  /// Jour du document et fin de validité, à minuit UTC, en millisecondes.
  final int dateMs;
  final int? validUntilMs;
  final Currency currency;
  final int amountCents, discountCents;
  final List<DocLine> lines;
  final List<QuoteSection> sections;

  /// Facture liée à un reçu ; `null` sinon.
  final String? docNumber;

  /// Signataire à l'émission.
  final String signer;
  final VerificationStatus status;

  /// Identifiant du reçu qui remplace celui-ci.
  final String? replacedBy;

  /// Fiche retirée : le public ne peut plus la lire.
  final bool withdrawn;
  final String? withdrawAuditId;

  /// Numéro de révision de la source copiée.
  final int rev;

  Map<String, Object?> toMap() => {
    'ws': ws,
    'kind': kind.name,
    'number': number,
    'dateMs': dateMs,
    'currency': currency.code,
    'amountCents': amountCents,
    'client': client,
    'subject': subject,
    'validUntilMs': validUntilMs,
    'lines': [for (final l in lines) l.toMap()],
    'sections': [for (final s in sections) s.toMap()],
    'discountCents': discountCents,
    'deposit': deposit,
    'delay': delay,
    'warranty': warranty,
    'docNumber': docNumber,
    'signer': signer,
    'status': status.name,
    'replacedBy': replacedBy,
    'withdrawn': withdrawn,
    'withdrawAuditId': withdrawAuditId,
    'rev': rev,
  };

  /// Lecture stricte : clé inconnue ou manquante, type ou valeur inattendus
  /// lèvent un [ArgumentError].
  factory Verification.fromMap(Map<String, Object?> map) {
    final r = StrictReader(map, 'fiche');
    final verification = Verification(
      ws: r.read('ws'),
      kind: VerificationKind.values.byName(r.read('kind')),
      number: r.read('number'),
      dateMs: r.read('dateMs'),
      currency: Currency.fromCode(r.read('currency')),
      amountCents: r.read('amountCents'),
      client: r.read('client'),
      subject: r.read('subject'),
      validUntilMs: r.read('validUntilMs'),
      lines: [for (final m in r.readMaps('lines')) DocLine.fromMap(m)],
      sections: [
        for (final m in r.readMaps('sections')) QuoteSection.fromMap(m),
      ],
      discountCents: r.read('discountCents'),
      deposit: r.read('deposit'),
      delay: r.read('delay'),
      warranty: r.read('warranty'),
      docNumber: r.read('docNumber'),
      signer: r.read('signer'),
      status: VerificationStatus.values.byName(r.read('status')),
      replacedBy: r.read('replacedBy'),
      withdrawn: r.read('withdrawn'),
      withdrawAuditId: r.read('withdrawAuditId'),
      rev: r.read('rev'),
    );
    r.done();
    return verification;
  }
}

/// Fiche publique d'un document, d'après ses champs Firestore. Rien d'autre
/// n'est copié : introduction, notes, échéance et auteur restent privés.
Map<String, Object?> documentVerification(
  String ws,
  Map<String, Object?> doc, {
  required String signer,
}) => {
  'ws': ws,
  'kind': doc['type'],
  'number': doc['number'],
  'dateMs': doc['dateMs'],
  'currency': doc['currency'],
  'amountCents': doc['totalCents'],
  'client': doc['clientName'],
  'subject': doc['subject'],
  'validUntilMs': doc['validUntilMs'],
  'lines': doc['lines'],
  'sections': doc['sections'],
  'discountCents': doc['discountCents'],
  'deposit': doc['deposit'],
  'delay': doc['delay'],
  'warranty': doc['warranty'],
  'docNumber': null,
  'signer': signer,
  'status': _publicStatus(doc['status'], {
    for (final s in DocType.fromCode('${doc['type']}').statuses) s.code,
  }),
  'rev': doc['rev'],
};

/// Fiche publique d'un reçu, d'après ses champs Firestore. L'encaisseur, le
/// livre et l'auteur restent privés.
Map<String, Object?> receiptVerification(
  String ws,
  Map<String, Object?> receipt, {
  required String signer,
}) => {
  'ws': ws,
  'kind': VerificationKind.receipt.name,
  'number': receipt['number'],
  'dateMs': receipt['dateMs'],
  'currency': receipt['currency'],
  'amountCents': receipt['amountCents'],
  'client': receipt['payer'],
  'subject': receipt['purpose'],
  'validUntilMs': null,
  'lines': const <Object?>[],
  'sections': const <Object?>[],
  'discountCents': 0,
  'deposit': '',
  'delay': '',
  'warranty': '',
  'docNumber': receipt['docNumber'],
  'signer': signer,
  'status': _publicStatus(receipt['status'], {
    for (final s in ReceiptStatus.values) s.name,
  }),
  'rev': receipt['rev'],
};

/// Les documents et les reçus écrivent tous deux `cancelled` une fois annulés.
/// Un état absent de [known], ou manquant, lève un [ArgumentError] : une fiche
/// n'est jamais « valide » par défaut.
String _publicStatus(Object? status, Set<String> known) {
  if (!known.contains(status)) {
    throw ArgumentError.value(status, 'status', 'fiche : état inconnu');
  }
  return (status == DocStatus.cancelled.code
          ? VerificationStatus.cancelled
          : VerificationStatus.valid)
      .name;
}

/// Signataire à l'émission, « Nom, fonction » : tous ceux du profil pour un
/// document, le dernier seul pour un [receipt]. Vide sans profil.
String signerLine(Organization? org, {required bool receipt}) {
  final all = org?.signatories ?? const <Signatory>[];
  final shown = receipt && all.isNotEmpty ? [all.last] : all;
  final names = [
    for (final s in shown)
      [
        s.name.trim(),
        s.title.trim(),
      ].where((text) => text.isNotEmpty).join(', '),
  ];
  return truncate(
    names.where((name) => name.isNotEmpty).join(' ; '),
    maxSignerLength,
  );
}
