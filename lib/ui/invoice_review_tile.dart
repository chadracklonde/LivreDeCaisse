import 'package:material_ui/material_ui.dart';

import '../domain/document.dart';
import '../domain/invoice_review.dart';
import '../domain/money.dart';

/// Une facture à examiner : son numéro, son total, son client, et un motif par
/// ligne. La même à l'accueil et dans « Factures à examiner ».
class InvoiceReviewTile extends StatelessWidget {
  const InvoiceReviewTile(
    this.review, {
    required this.onOpen,
    this.gapSeen = false,
    super.key,
  });

  final InvoiceReview review;
  final void Function(Document) onOpen;

  /// Tous les écarts de taux de la facture ont déjà été vus.
  final bool gapSeen;

  String _reason(ReviewReason reason) => switch (reason) {
    ReviewReason.overpaid =>
      'Payée en trop de '
          '${formatMoney(review.settlement.overpaidCents, review.invoice.currency)}'
          ' — à examiner',
    ReviewReason.mismatched =>
      'À vérifier : paiement imputé dans une autre devise que la facture',
    ReviewReason.rateGap =>
      'Paiement à écart de taux — ${gapSeen ? 'déjà vu' : 'à examiner'}',
    ReviewReason.cancelledPaid => 'Facture annulée avec un paiement',
  };

  @override
  Widget build(BuildContext context) {
    final d = review.invoice;
    return Card(
      child: ListTile(
        minTileHeight: 48,
        leading: Icon(
          review.reasons.first == ReviewReason.rateGap
              ? Icons.currency_exchange
              : Icons.warning_amber,
          color: Theme.of(context).colorScheme.error,
        ),
        title: Text(
          'n° ${d.number} · ${formatMoney(d.totalCents, d.currency)}',
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (d.clientName.isNotEmpty) Text(d.clientName),
            for (final r in review.reasons) Text(_reason(r)),
          ],
        ),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => onOpen(d),
      ),
    );
  }
}
