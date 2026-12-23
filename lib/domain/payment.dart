import 'package:cloud_firestore/cloud_firestore.dart';

import 'audit_entry.dart';
import 'money.dart';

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
  };

  /// Lecture stricte : clé inconnue ou manquante, type ou valeur inattendus
  /// lèvent un [ArgumentError].
  factory Payment.fromMap(String id, Map<String, Object?> map) {
    final seen = <String>{};
    T read<T>(String key) {
      seen.add(key);
      final v = map[key];
      if (!map.containsKey(key)) {
        throw ArgumentError.value(v, key, 'paiement : clé manquante');
      }
      return v is T
          ? v
          : throw ArgumentError.value(v, key, 'paiement : $T attendu');
    }

    final payment = Payment(
      id: id,
      docId: read('docId'),
      docNumber: read('docNumber'),
      clientId: read('clientId'),
      payer: read('payer'),
      bookId: read('bookId'),
      method: PaymentMethod.values.byName(read('method')),
      currency: Currency.fromCode(read('currency')),
      amountCents: read('amountCents'),
      creditCurrency: Currency.fromCode(read('creditCurrency')),
      creditCents: read('creditCents'),
      rateX100: read('rateX100'),
      dateMs: read('dateMs'),
      note: read('note'),
      opId: read('opId'),
      createdByUid: read('createdByUid'),
      createdByName: read('createdByName'),
      createdAsInterim: read('createdAsInterim'),
      createdAt: read('createdAt'),
      status: PaymentStatus.values.byName(read('status')),
      cancelOpId: read('cancelOpId'),
      cancelReason: read('cancelReason'),
      cancelledByUid: read('cancelledByUid'),
      cancelledByName: read('cancelledByName'),
      cancelledAtMs: read('cancelledAtMs'),
      cancelledAsInterim: read('cancelledAsInterim'),
      cancelStampedAt: serverTimeFrom(read<Timestamp?>('cancelStampedAt')),
      excessAcceptedCents: read('excessAcceptedCents'),
      excessAcceptedByUid: read('excessAcceptedByUid'),
      excessAcceptedByName: read('excessAcceptedByName'),
      excessAcceptedAtMs: read('excessAcceptedAtMs'),
    );
    for (final key in map.keys) {
      if (!seen.contains(key)) {
        throw ArgumentError.value(map[key], key, 'paiement : clé inconnue');
      }
    }
    return payment;
  }
}
