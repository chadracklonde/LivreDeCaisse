import 'package:cloud_firestore/cloud_firestore.dart';

import 'audit_entry.dart';
import 'money.dart';
import 'strict_reader.dart';

/// Longueurs maximales du payeur, de la note et du motif d'annulation.
const int maxPayerLength = 120;
const int maxPaymentNoteLength = 500;
const int maxCancelReasonLength = 200;

/// Mode de paiement ; le nom (`name`) est stocké dans Firestore.
enum PaymentMethod {
  cash('Espèces'),
  transfer('Virement'),
  mobileMoney('Mobile money'),
  cheque('Chèque'),
  other('Autre');

  const PaymentMethod(this.labelFr);

  final String labelFr;
}

/// État d'un paiement : un paiement annulé ne revient pas.
enum PaymentStatus { active, cancelled }

/// Encaissement d'une facture, en une ou plusieurs fois. La facture n'est
/// jamais réécrite : son règlement se calcule (`settlementOf`).
class Payment {
  const Payment({
    required this.id,
    required this.docId,
    required this.docNumber,
    required this.clientId,
    required this.payer,
    required this.bookId,
    required this.method,
    required this.currency,
    required this.amountCents,
    required this.creditCurrency,
    required this.creditCents,
    required this.rateX100,
    required this.dateMs,
    required this.note,
    required this.opId,
    required this.createdByUid,
    required this.createdByName,
    required this.createdAsInterim,
    required this.createdAt,
    required this.status,
    this.cancelOpId,
    this.cancelReason,
    this.cancelledByUid,
    this.cancelledByName,
    this.cancelledAtMs,
    this.cancelledAsInterim,
    this.cancelStampedAt,
    this.excessAcceptedCents,
    this.excessAcceptedByUid,
    this.excessAcceptedByName,
    this.excessAcceptedAtMs,
    this.receiptId,
  });

  final String id, docId, docNumber, payer, bookId, note;

  /// Tiers copié de la facture ; `null` si elle n'en a pas.
  final String? clientId;
  final PaymentMethod method;

  /// Ce qui entre en caisse.
  final Currency currency;
  final int amountCents;

  /// Ce qui est retiré de la facture, dans la devise de celle-ci.
  final Currency creditCurrency;
  final int creditCents;

  /// Taux du jour, figé : francs congolais pour 1 USD, multipliés par 100.
  final int rateX100;

  /// Jour du paiement, à minuit UTC, en millisecondes. Ne jamais lui
  /// appliquer `toLocal()`.
  final int dateMs;

  /// Opération de caisse écrite dans le même lot.
  final String opId;
  final String createdByUid, createdByName;
  final bool createdAsInterim;

  /// Heure de saisie de l'appareil, en millisecondes.
  final int createdAt;
  final PaymentStatus status;

  /// Contre-écriture et trace de l'annulation ; `null` tant qu'il est actif.
  final String? cancelOpId, cancelReason, cancelledByUid, cancelledByName;
  final bool? cancelledAsInterim;

  /// Heure de l'annulation selon l'appareil, en millisecondes : à afficher,
  /// jamais à utiliser pour chercher les annulations récentes.
  final int? cancelledAtMs;

  /// Heure de l'annulation selon le serveur, en UTC, à la milliseconde. `null`
  /// si le paiement est actif, ou annulé hors ligne et pas encore synchronisé.
  /// Annuler l'écrit avec `FieldValue.serverTimestamp()` : les règles refusent
  /// toute autre valeur.
  final DateTime? cancelStampedAt;

  /// Excédent total de la facture accepté par un responsable, dans la devise
  /// de la facture ; `null` sans accord.
  final int? excessAcceptedCents, excessAcceptedAtMs;
  final String? excessAcceptedByUid, excessAcceptedByName;

  /// Dernier reçu émis pour ce paiement, même annulé depuis ; `null` sans reçu.
  final String? receiptId;

  bool get isActive => status == PaymentStatus.active;

  /// Titres de l'opération de caisse et de sa contre-écriture.
  String get title => 'Paiement facture $docNumber';
  String get cancelTitle => 'Annulation du paiement facture $docNumber';

  /// Document Firestore (sans `id`, porté par le chemin) ; toutes les clés y
  /// sont toujours, même vides.
  Map<String, Object?> toMap() => {
    'docId': docId,
    'docNumber': docNumber,
    'clientId': clientId,
    'payer': payer,
    'bookId': bookId,
    'method': method.name,
    'currency': currency.code,
    'amountCents': amountCents,
    'creditCurrency': creditCurrency.code,
    'creditCents': creditCents,
    'rateX100': rateX100,
    'dateMs': dateMs,
    'note': note,
    'opId': opId,
    'createdByUid': createdByUid,
    'createdByName': createdByName,
    'createdAsInterim': createdAsInterim,
    'createdAt': createdAt,
    'status': status.name,
    'cancelOpId': cancelOpId,
    'cancelReason': cancelReason,
    'cancelledByUid': cancelledByUid,
    'cancelledByName': cancelledByName,
    'cancelledAtMs': cancelledAtMs,
    'cancelledAsInterim': cancelledAsInterim,
    'cancelStampedAt': switch (cancelStampedAt) {
      final at? => Timestamp.fromDate(at),
      null => null,
    },
    'excessAcceptedCents': excessAcceptedCents,
    'excessAcceptedByUid': excessAcceptedByUid,
    'excessAcceptedByName': excessAcceptedByName,
    'excessAcceptedAtMs': excessAcceptedAtMs,
    'receiptId': receiptId,
  };

  /// Lecture stricte : clé inconnue ou manquante, type ou valeur inattendus
  /// lèvent un [ArgumentError].
  factory Payment.fromMap(String id, Map<String, Object?> map) {
    final r = StrictReader(map, 'paiement');
    final payment = Payment(
      id: id,
      docId: r.read('docId'),
      docNumber: r.read('docNumber'),
      clientId: r.read('clientId'),
      payer: r.read('payer'),
      bookId: r.read('bookId'),
      method: PaymentMethod.values.byName(r.read('method')),
      currency: Currency.fromCode(r.read('currency')),
      amountCents: r.read('amountCents'),
      creditCurrency: Currency.fromCode(r.read('creditCurrency')),
      creditCents: r.read('creditCents'),
      rateX100: r.read('rateX100'),
      dateMs: r.read('dateMs'),
      note: r.read('note'),
      opId: r.read('opId'),
      createdByUid: r.read('createdByUid'),
      createdByName: r.read('createdByName'),
      createdAsInterim: r.read('createdAsInterim'),
      createdAt: r.read('createdAt'),
      status: PaymentStatus.values.byName(r.read('status')),
      cancelOpId: r.read('cancelOpId'),
      cancelReason: r.read('cancelReason'),
      cancelledByUid: r.read('cancelledByUid'),
      cancelledByName: r.read('cancelledByName'),
      cancelledAtMs: r.read('cancelledAtMs'),
      cancelledAsInterim: r.read('cancelledAsInterim'),
      cancelStampedAt: serverTimeFrom(r.read<Timestamp?>('cancelStampedAt')),
      excessAcceptedCents: r.read('excessAcceptedCents'),
      excessAcceptedByUid: r.read('excessAcceptedByUid'),
      excessAcceptedByName: r.read('excessAcceptedByName'),
      excessAcceptedAtMs: r.read('excessAcceptedAtMs'),
      receiptId: r.read('receiptId'),
    );
    r.done();
    return payment;
  }
}
