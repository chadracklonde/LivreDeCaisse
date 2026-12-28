import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/payment.dart';

import 'doc_fixtures.dart';

/// Paiement de test ; l'imputation suit le montant et le taux sauf si elle est
/// imposée. Les champs d'annulation et d'accord sont remplis ensemble.
Payment pay({
  String id = 'p1',
  String docId = 'd1',
  String docNumber = '1/X/2026',
  String? clientId,
  String payer = 'Client',
  String bookId = 'b1',
  PaymentMethod method = PaymentMethod.cash,
  int amountCents = 5000,
  Currency currency = Currency.usd,
  int? creditCents,
  Currency creditCurrency = Currency.usd,
  int rateX100 = 284550,
  int? dateMs,
  String note = '',
  String createdByUid = 'u1',
  String createdByName = 'Caissier',
  bool createdAsInterim = false,
  int? createdAt,
  bool cancelled = false,
  String cancelReason = 'Erreur de saisie',
  String cancelledByUid = 'u2',
  String cancelledByName = 'Chargé',
  int? cancelledAtMs,
  bool cancelledAsInterim = false,
  DateTime? cancelStampedAt,
  int? excessAcceptedCents,
  String? receiptId,
}) {
  final accepted = excessAcceptedCents != null;
  return Payment(
    id: id,
    docId: docId,
    docNumber: docNumber,
    clientId: clientId,
    payer: payer,
    bookId: bookId,
    method: method,
    currency: currency,
    amountCents: amountCents,
    creditCurrency: creditCurrency,
    creditCents:
        creditCents ??
        convertCents(
          amountCents,
          from: currency,
          to: creditCurrency,
          rateX100: rateX100,
        ),
    rateX100: rateX100,
    dateMs: dateMs ?? day(2026, 12, 15),
    note: note,
    opId: 'op-$id',
    createdByUid: createdByUid,
    createdByName: createdByName,
    createdAsInterim: createdAsInterim,
    createdAt: createdAt ?? day(2026, 12, 15),
    status: cancelled ? PaymentStatus.cancelled : PaymentStatus.active,
    cancelOpId: cancelled ? 'cancel-$id' : null,
    cancelReason: cancelled ? cancelReason : null,
    cancelledByUid: cancelled ? cancelledByUid : null,
    cancelledByName: cancelled ? cancelledByName : null,
    cancelledAtMs: cancelled ? cancelledAtMs ?? day(2026, 12, 16) : null,
    cancelledAsInterim: cancelled ? cancelledAsInterim : null,
    cancelStampedAt: cancelled
        ? cancelStampedAt ?? DateTime.utc(2026, 12, 16)
        : null,
    excessAcceptedCents: excessAcceptedCents,
    excessAcceptedByUid: accepted ? 'u3' : null,
    excessAcceptedByName: accepted ? 'Directeur' : null,
    excessAcceptedAtMs: accepted ? day(2026, 12, 17) : null,
    receiptId: receiptId,
  );
}
