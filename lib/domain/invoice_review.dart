import 'document.dart';
import 'payment.dart';
import 'settlement.dart';

/// Pourquoi une facture est à examiner, du plus pressant au moins pressant.
///
/// [cancelledPaid] vient en premier : la caisse garde l'argent d'une facture qui
/// n'existe plus, et l'accueil, qui ne montre que les premières lignes, est seul
/// à le dire. Il ne se combine avec aucun autre motif.
enum ReviewReason { cancelledPaid, overpaid, mismatched, rateGap }

/// Une facture à examiner, avec tous ses motifs.
class InvoiceReview {
  const InvoiceReview({
    required this.invoice,
    required this.settlement,
    required this.reasons,
  });

  final Document invoice;
  final Settlement settlement;

  /// Dans l'ordre de l'énumération, jamais vide.
  final List<ReviewReason> reasons;
}

/// Factures de [docs] à examiner, par premier motif, puis dans l'ordre reçu.
/// [byDoc] : paiements par identifiant de facture ; [gapSeen] dit si l'écart de
/// taux d'un paiement a déjà été vu.
///
/// [manager] faux : seulement les factures annulées avec un paiement.
List<InvoiceReview> invoicesToReview(
  List<Document> docs,
  Map<String, List<Payment>> byDoc, {
  required bool manager,
  required bool Function(String paymentId) gapSeen,
}) {
  final byReason = {for (final r in ReviewReason.values) r: <InvoiceReview>[]};
  for (final d in docs) {
    if (d.type != DocType.invoice) continue;
    final paid = byDoc[d.id] ?? const <Payment>[];
    final s = settlementOf(d, paid);
    final reasons = [
      // `settlementOf` ne connaît pas l'annulation d'une facture.
      if (d.status == DocStatus.cancelled) ...[
        if (s.activeCount > 0) ReviewReason.cancelledPaid,
      ] else if (manager) ...[
        if (s.excessToReview) ReviewReason.overpaid,
        if (s.mismatched) ReviewReason.mismatched,
        if (paid.any((p) => rateGapOf(p) != null && !gapSeen(p.id)))
          ReviewReason.rateGap,
      ],
    ];
    if (reasons.isEmpty) continue;
    byReason[reasons.first]!.add(
      InvoiceReview(invoice: d, settlement: s, reasons: reasons),
    );
  }
  return [for (final group in byReason.values) ...group];
}
