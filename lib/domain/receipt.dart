import 'dart:math' as math;

import 'package:cloud_firestore/cloud_firestore.dart';

import 'amount_words.dart';
import 'audit_entry.dart';
import 'document.dart';
import 'document_math.dart';
import 'member.dart';
import 'money.dart';
import 'numbering.dart';
import 'operation.dart';
import 'payment.dart';
import 'strict_reader.dart';
import 'truncate.dart';

/// Longueurs maximales du motif et de la somme en toutes lettres.
const int maxPurposeLength = 200;
const int maxAmountWordsLength = 300;

/// D'où vient l'argent : un paiement de facture ou une entrée de caisse ; le
/// nom (`name`) est stocké dans Firestore.
enum ReceiptSource { payment, entry }

/// État d'un reçu : un reçu annulé ne revient pas.
enum ReceiptStatus { active, cancelled }

/// Identifiant d'un reçu : sa source et son rang. Le serveur garantit ainsi un
/// seul reçu actif par paiement ou par entrée.
String receiptId(String sourceId, int issue) => '$sourceId-$issue';

/// Reçu remis à celui qui a payé. Seul son numéro se corrige ; pour le reste,
/// on l'annule et on en émet un autre.
class Receipt {
  const Receipt({
    required this.id,
    required this.number,
    required this.dateMs,
    required this.sourceKind,
    required this.sourceId,
    required this.issue,
    required this.bookId,
    required this.docId,
    required this.docNumber,
    required this.sourceDateMs,
    required this.method,
    required this.payer,
    required this.purpose,
    required this.currency,
    required this.amountCents,
    required this.amountWords,
    required this.collectedByName,
    required this.collectedAsInterim,
    required this.createdByUid,
    required this.createdByName,
    required this.createdAsInterim,
    required this.createdAt,
    required this.status,
    this.cancelReason,
    this.cancelledByUid,
    this.cancelledByName,
    this.cancelledAtMs,
    this.cancelledAsInterim,
    this.cancelStampedAt,
    this.lastAuditId,
    required this.rev,
  });

  final String id, number, sourceId, bookId, payer, purpose, amountWords;

  /// Jour du reçu et jour de la source, à minuit UTC, en millisecondes. Le
  /// reçu n'est jamais daté avant sa source.
  final int dateMs, sourceDateMs;
  final ReceiptSource sourceKind;

  /// Rang du reçu pour cette source : 2 après l'annulation du premier.
  final int issue;

  /// Facture payée et mode de paiement ; `null` pour une entrée de caisse.
  final String? docId, docNumber;
  final PaymentMethod? method;
  final Currency currency;
  final int amountCents;

  /// Celui qui a encaissé l'argent, qui n'est pas toujours l'auteur du reçu.
  final String collectedByName;
  final bool collectedAsInterim;
  final String createdByUid, createdByName;
  final bool createdAsInterim;

  /// Heure de saisie de l'appareil, en millisecondes.
  final int createdAt;
  final ReceiptStatus status;

  /// Trace de l'annulation ; `null` tant que le reçu est actif.
  final String? cancelReason, cancelledByUid, cancelledByName;
  final int? cancelledAtMs;
  final bool? cancelledAsInterim;

  /// Heure de l'annulation selon le serveur, en UTC. `null` si le reçu est
  /// actif, ou annulé hors ligne et pas encore synchronisé.
  final DateTime? cancelStampedAt;

  /// Entrée du journal de la dernière correction ou annulation faite sans le
  /// paiement ; `null` sinon.
  final String? lastAuditId;
  final int rev;

  bool get isActive => status == ReceiptStatus.active;

  /// Document Firestore (sans `id`, porté par le chemin) ; toutes les clés y
  /// sont toujours, même vides.
  Map<String, Object?> toMap() => {
    'number': number,
    'dateMs': dateMs,
    'sourceKind': sourceKind.name,
    'sourceId': sourceId,
    'issue': issue,
    'bookId': bookId,
    'docId': docId,
    'docNumber': docNumber,
    'sourceDateMs': sourceDateMs,
    'method': method?.name,
    'payer': payer,
    'purpose': purpose,
    'currency': currency.code,
    'amountCents': amountCents,
    'amountWords': amountWords,
    'collectedByName': collectedByName,
    'collectedAsInterim': collectedAsInterim,
    'createdByUid': createdByUid,
    'createdByName': createdByName,
    'createdAsInterim': createdAsInterim,
    'createdAt': createdAt,
    'status': status.name,
    'cancelReason': cancelReason,
    'cancelledByUid': cancelledByUid,
    'cancelledByName': cancelledByName,
    'cancelledAtMs': cancelledAtMs,
    'cancelledAsInterim': cancelledAsInterim,
    'cancelStampedAt': switch (cancelStampedAt) {
      final at? => Timestamp.fromDate(at),
      null => null,
    },
    'lastAuditId': lastAuditId,
    'rev': rev,
  };

  /// Lecture stricte : clé inconnue ou manquante, type ou valeur inattendus
  /// lèvent un [ArgumentError].
  factory Receipt.fromMap(String id, Map<String, Object?> map) {
    final r = StrictReader(map, 'reçu');
    final receipt = Receipt(
      id: id,
      number: r.read('number'),
      dateMs: r.read('dateMs'),
      sourceKind: ReceiptSource.values.byName(r.read('sourceKind')),
      sourceId: r.read('sourceId'),
      issue: r.read('issue'),
      bookId: r.read('bookId'),
      docId: r.read('docId'),
      docNumber: r.read('docNumber'),
      sourceDateMs: r.read('sourceDateMs'),
      method: switch (r.read<String?>('method')) {
        final name? => PaymentMethod.values.byName(name),
        null => null,
      },
      payer: r.read('payer'),
      purpose: r.read('purpose'),
      currency: Currency.fromCode(r.read('currency')),
      amountCents: r.read('amountCents'),
      amountWords: r.read('amountWords'),
      collectedByName: r.read('collectedByName'),
      collectedAsInterim: r.read('collectedAsInterim'),
      createdByUid: r.read('createdByUid'),
      createdByName: r.read('createdByName'),
      createdAsInterim: r.read('createdAsInterim'),
      createdAt: r.read('createdAt'),
      status: ReceiptStatus.values.byName(r.read('status')),
      cancelReason: r.read('cancelReason'),
      cancelledByUid: r.read('cancelledByUid'),
      cancelledByName: r.read('cancelledByName'),
      cancelledAtMs: r.read('cancelledAtMs'),
      cancelledAsInterim: r.read('cancelledAsInterim'),
      cancelStampedAt: serverTimeFrom(r.read<Timestamp?>('cancelStampedAt')),
      lastAuditId: r.read('lastAuditId'),
      rev: r.read('rev'),
    );
    r.done();
    return receipt;
  }
}

/// Ce que l'utilisateur relit et corrige avant d'émettre un reçu ; le reste
/// est copié de la source.
class ReceiptDraft {
  const ReceiptDraft({
    required this.number,
    required this.dateMs,
    required this.payer,
    required this.purpose,
    required this.amountWords,
  });

  final String number, payer, purpose, amountWords;

  /// Jour du reçu, à minuit UTC, en millisecondes.
  final int dateMs;
}

/// Valeurs proposées pour le reçu d'un paiement. [todayMs] : jour courant, à
/// minuit UTC ; le reçu n'est jamais daté avant le paiement.
ReceiptDraft draftForPayment(
  Payment p, {
  Document? invoice,
  required String number,
  required int todayMs,
}) {
  final subject = invoice?.subject.trim() ?? '';
  return ReceiptDraft(
    number: number,
    dateMs: math.max(todayMs, p.dateMs),
    payer: p.payer.trim().isEmpty ? invoice?.clientName ?? '' : p.payer,
    purpose: truncate(
      subject.isEmpty ? 'Paiement de la facture n° ${p.docNumber}' : subject,
      maxPurposeLength,
    ),
    amountWords: amountWordsLine(p.amountCents, p.currency),
  );
}

/// Valeurs proposées pour le reçu d'une entrée de caisse. Une entrée ne dit pas
/// qui a payé : le payeur reste à saisir.
ReceiptDraft draftForEntry(
  Operation op, {
  required String number,
  required int todayMs,
}) => ReceiptDraft(
  number: number,
  dateMs: math.max(todayMs, dateToMs(op.date)!),
  payer: '',
  purpose: truncate(op.title, maxPurposeLength),
  amountWords: amountWordsLine(op.amountCents, op.currency),
);

/// Premier défaut du reçu à émettre, en français, ou `null`. [sourceDateMs] :
/// jour du paiement ou de l'entrée.
String? receiptProblem(ReceiptDraft d, {required int sourceDateMs}) {
  String? text(String value, int max, String empty, String subject) {
    if (value.trim().isEmpty) return empty;
    return value.length > max
        ? '$subject ne peut pas dépasser $max caractères.'
        : null;
  }

  return text(
        d.number,
        maxNumberLength,
        'Saisissez le numéro du reçu.',
        'Le numéro du reçu',
      ) ??
      officialNumberProblem(d.number.trim(), d.dateMs) ??
      text(
        d.payer,
        maxPayerLength,
        'Saisissez le nom du payeur.',
        'Le nom du payeur',
      ) ??
      text(
        d.purpose,
        maxPurposeLength,
        'Saisissez le motif du reçu.',
        'Le motif du reçu',
      ) ??
      text(
        d.amountWords,
        maxAmountWordsLength,
        'Saisissez la somme en toutes lettres.',
        'La somme en toutes lettres',
      ) ??
      (d.dateMs < sourceDateMs
          ? 'Le reçu ne peut pas être daté avant le '
                '${formatDay(dateFromMs(sourceDateMs)!)}, jour où l\'argent '
                'a été reçu.'
          : null);
}

/// Vrai si [op] est bien l'entrée de caisse de [r], toujours active, avec le
/// même jour et la même somme.
bool receiptMatchesEntry(Receipt r, Operation op) =>
    r.sourceKind == ReceiptSource.entry &&
    r.sourceId == op.id &&
    r.bookId == op.bookId &&
    op.kind == OpKind.entree &&
    op.status == OpStatus.active &&
    r.currency == op.currency &&
    r.amountCents == op.amountCents &&
    r.sourceDateMs == dateToMs(op.date);
