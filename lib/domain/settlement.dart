import 'dart:math';

import 'document.dart';
import 'money.dart';
import 'payment.dart';

/// Délai de paiement, en jours, d'une facture sans échéance.
const int defaultDueDays = 30;

const int _dayMs = Duration.millisecondsPerDay;

/// État de règlement d'une facture : calculé, jamais stocké.
enum SettlementStatus {
  unpaid('En attente'),
  partial('Partiellement payée'),
  paid('Payée');

  const SettlementStatus(this.labelFr);

  final String labelFr;
}

/// Règlement d'une facture d'après ses paiements ; les montants sont dans la
/// devise de la facture.
class Settlement {
  const Settlement({
    required this.totalCents,
    required this.creditedCents,
    required this.activeCount,
    required this.mismatched,
    required this.acceptedExcessCents,
  });

  final int totalCents, creditedCents;

  /// Paiements actifs, y compris ceux d'une autre devise de facture.
  final int activeCount;

  /// Un paiement actif est imputé dans une autre devise que celle de la
  /// facture : il n'est pas compté, la facture est à vérifier.
  final bool mismatched;

  /// Plus grand excédent accepté sur un paiement actif imputé dans la devise
  /// de la facture ; 0 sans accord. Un accord dans une autre devise ne se
  /// compare pas à [overpaidCents] : il cacherait un trop-perçu.
  final int acceptedExcessCents;

  int get remainingCents => max(0, totalCents - creditedCents);
  int get overpaidCents => max(0, creditedCents - totalCents);
  bool get excessToReview => overpaidCents > acceptedExcessCents;

  SettlementStatus get status => creditedCents >= totalCents
      ? SettlementStatus.paid
      : creditedCents > 0
      ? SettlementStatus.partial
      : SettlementStatus.unpaid;
}

/// Règlement de [invoice] ; [payments] sont les siens, annulés compris. Montants
/// et accords ne comptent que dans la devise de la facture, pour qu'un accord
/// dans l'autre devise ne cache jamais un trop-perçu.
Settlement settlementOf(Document invoice, Iterable<Payment> payments) {
  var credited = 0, count = 0, accepted = 0;
  var mismatched = false;
  for (final p in payments) {
    if (!p.isActive) continue;
    count++;
    if (p.creditCurrency == invoice.currency) {
      credited += p.creditCents;
      accepted = max(accepted, p.excessAcceptedCents ?? 0);
    } else {
      mismatched = true;
    }
  }
  return Settlement(
    totalCents: invoice.totalCents,
    creditedCents: credited,
    activeCount: count,
    mismatched: mismatched,
    acceptedExcessCents: accepted,
  );
}

/// Montant à encaisser en [paid] pour solder [remainingCents] ; au moins un
/// centime s'il reste quelque chose, sinon un petit reste serait impossible à
/// solder. 0 s'il ne reste rien.
int suggestedAmountCents(
  int remainingCents, {
  required Currency invoice,
  required Currency paid,
  required int rateX100,
}) => remainingCents <= 0
    ? 0
    : max(
        1,
        convertCents(
          remainingCents,
          from: invoice,
          to: paid,
          rateX100: rateX100,
        ),
      );

/// Montant retiré de la facture pour [amountCents] encaissés en [paid]. Le
/// montant proposé solde exactement le reste, sans écart d'arrondi. 0 si le
/// montant est trop petit pour la devise de la facture.
int creditFor(
  int amountCents, {
  required Currency paid,
  required Currency invoice,
  required int rateX100,
  required int remainingCents,
}) {
  if (paid == invoice) return amountCents;
  if (remainingCents > 0 &&
      amountCents ==
          suggestedAmountCents(
            remainingCents,
            invoice: invoice,
            paid: paid,
            rateX100: rateX100,
          )) {
    return remainingCents;
  }
  return convertCents(amountCents, from: paid, to: invoice, rateX100: rateX100);
}

/// Échéance de la facture, à minuit UTC : celle qu'elle porte, sinon
/// [defaultDueDays] jours après sa date.
int effectiveDueMs(Document invoice) =>
    invoice.dueMs ?? invoice.dateMs + defaultDueDays * _dayMs;

/// Facture non annulée qui a un reste à payer.
bool _isReceivable(Document d, Settlement s) =>
    _counts(d) && s.remainingCents > 0;

/// Facture non annulée : ni pro forma, ni devis.
bool _counts(Document d) =>
    d.type == DocType.invoice && d.status != DocStatus.cancelled;

/// Vrai si l'échéance est passée ([todayMs] : minuit UTC du jour) et qu'il
/// reste à payer ; le jour même n'est pas en retard.
bool isOverdue(Document invoice, Settlement s, int todayMs) =>
    _isReceivable(invoice, s) && effectiveDueMs(invoice) < todayMs;

/// Chiffres des factures d'une devise.
class InvoiceTotals {
  const InvoiceTotals({
    this.collectedCents = 0,
    this.toCollectCents = 0,
    this.overpaidCents = 0,
    this.monthTurnoverCents = 0,
  });

  /// Total imputé par les paiements, trop-perçus compris.
  final int collectedCents;

  /// Somme des restes à payer.
  final int toCollectCents;
  final int overpaidCents;

  /// Total des factures datées du mois.
  final int monthTurnoverCents;
}

/// Totaux par devise de facture, factures non annulées seulement ; une devise
/// sans facture est absente. [byDoc] : paiements par identifiant de facture.
/// Le mois est celui de [todayMs] (minuit UTC du jour).
Map<Currency, InvoiceTotals> computeInvoiceTotals(
  List<Document> docs,
  Map<String, List<Payment>> byDoc,
  int todayMs,
) {
  final month = _month(todayMs);
  final totals = <Currency, InvoiceTotals>{};
  for (final d in docs) {
    if (!_counts(d)) continue;
    final s = settlementOf(d, byDoc[d.id] ?? const []);
    final t = totals[d.currency] ?? const InvoiceTotals();
    totals[d.currency] = InvoiceTotals(
      collectedCents: t.collectedCents + s.creditedCents,
      toCollectCents: t.toCollectCents + s.remainingCents,
      overpaidCents: t.overpaidCents + s.overpaidCents,
      monthTurnoverCents:
          t.monthTurnoverCents + (_month(d.dateMs) == month ? d.totalCents : 0),
    );
  }
  return totals;
}

(int, int) _month(int ms) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
  return (d.year, d.month);
}

/// Une ligne de « À encaisser ».
class Receivable {
  const Receivable({
    required this.invoice,
    required this.settlement,
    required this.dueMs,
    required this.daysLate,
  });

  final Document invoice;
  final Settlement settlement;

  /// Échéance à minuit UTC, et jours écoulés depuis (0 si elle n'est pas
  /// passée).
  final int dueMs, daysLate;

  bool get overdue => daysLate > 0;
}

/// Factures non annulées qui ont un reste à payer, de la plus ancienne échéance
/// à la plus récente (puis par date et par identifiant).
List<Receivable> receivablesOf(
  List<Document> docs,
  Map<String, List<Payment>> byDoc,
  int todayMs,
) {
  final result = <Receivable>[];
  for (final d in docs) {
    final s = settlementOf(d, byDoc[d.id] ?? const []);
    if (!_isReceivable(d, s)) continue;
    final due = effectiveDueMs(d);
    result.add(
      Receivable(
        invoice: d,
        settlement: s,
        dueMs: due,
        daysLate: max(0, (todayMs - due) ~/ _dayMs),
      ),
    );
  }
  return result..sort((a, b) {
    final byDue = a.dueMs.compareTo(b.dueMs);
    if (byDue != 0) return byDue;
    final byDate = a.invoice.dateMs.compareTo(b.invoice.dateMs);
    return byDate != 0 ? byDate : a.invoice.id.compareTo(b.invoice.id);
  });
}

/// Écart entre le taux qui ressort des deux montants d'un paiement et celui
/// qu'il porte ; les deux sont des francs congolais pour 1 USD, ×100.
class RateGap {
  const RateGap({required this.effectiveX100, required this.rateX100});

  final int effectiveX100, rateX100;

  /// Écart en dixièmes de pour cent, sans signe. Tronqué : un écart de 99,98 %
  /// ne se lit pas 100 %.
  int get tenthsOfPercent =>
      (BigInt.from(effectiveX100 - rateX100).abs() *
              BigInt.from(1000) ~/
              BigInt.from(rateX100))
          .toInt();
}

/// Écart de plus de [rateWarnPercent] % du paiement [p], comme l'avertit la
/// feuille « Encaisser » ; `null` sinon, ou si [p] est annulé ou sans
/// conversion.
///
/// Un montant obtenu de l'autre au centime près n'est pas un écart : sur de
/// petites sommes, l'arrondi seul dépasse 5 %.
RateGap? rateGapOf(Payment p) {
  if (!p.isActive || p.currency == p.creditCurrency || p.rateX100 < 1) {
    return null;
  }
  final (usd, cdf) = p.currency == Currency.usd
      ? (p.amountCents, p.creditCents)
      : (p.creditCents, p.amountCents);
  final effective = effectiveRateX100(usdCents: usd, cdfCents: cdf);
  if (effective == null ||
      !differsByMoreThan(effective, p.rateX100, rateWarnPercent)) {
    return null;
  }
  final credit = convertCents(
    p.amountCents,
    from: p.currency,
    to: p.creditCurrency,
    rateX100: p.rateX100,
  );
  final amount = suggestedAmountCents(
    p.creditCents,
    invoice: p.creditCurrency,
    paid: p.currency,
    rateX100: p.rateX100,
  );
  return credit == p.creditCents || amount == p.amountCents
      ? null
      : RateGap(effectiveX100: effective, rateX100: p.rateX100);
}
