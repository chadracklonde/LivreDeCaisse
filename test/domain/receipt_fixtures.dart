import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/payment.dart';
import 'package:livre_de_caisse/domain/receipt.dart';

import 'doc_fixtures.dart';

/// Reçu de test, d'un paiement ou, avec [entry], d'une entrée de caisse. Les
/// champs d'annulation sont remplis ensemble.
Receipt receipt({
  String id = 'p1-1',
  String number = '0151/DR/RTC-MALI/2026',
  int? dateMs,
  bool entry = false,
  String? sourceId,
  int issue = 1,
  String bookId = 'b1',
  int? sourceDateMs,
  String payer = 'Fondation X',
  String purpose = 'Diffusion de spots',
  Currency currency = Currency.usd,
  int amountCents = 5000,
  String amountWords = 'Cinquante dollars américains.',
  bool cancelled = false,
}) => Receipt(
  id: id,
  number: number,
  dateMs: dateMs ?? day(2026, 12, 15),
  sourceKind: entry ? ReceiptSource.entry : ReceiptSource.payment,
  sourceId: sourceId ?? (entry ? 'o1' : 'p1'),
  issue: issue,
  bookId: bookId,
  docId: entry ? null : 'd1',
  docNumber: entry ? null : '145/DR-RTCMALI/2026',
  sourceDateMs: sourceDateMs ?? day(2026, 12, 15),
  method: entry ? null : PaymentMethod.cash,
  payer: payer,
  purpose: purpose,
  currency: currency,
  amountCents: amountCents,
  amountWords: amountWords,
  collectedByName: 'Caissier',
  collectedAsInterim: false,
  createdByUid: 'u1',
  createdByName: 'Caissier',
  createdAsInterim: false,
  createdAt: day(2026, 12, 15),
  status: cancelled ? ReceiptStatus.cancelled : ReceiptStatus.active,
  cancelReason: cancelled ? 'Erreur de saisie' : null,
  cancelledByUid: cancelled ? 'u2' : null,
  cancelledByName: cancelled ? 'Directeur' : null,
  cancelledAtMs: cancelled ? day(2026, 12, 16) : null,
  cancelledAsInterim: cancelled ? false : null,
  cancelStampedAt: cancelled ? DateTime.utc(2026, 12, 16) : null,
  lastAuditId: cancelled ? 'a1' : null,
  rev: cancelled ? 2 : 1,
);
