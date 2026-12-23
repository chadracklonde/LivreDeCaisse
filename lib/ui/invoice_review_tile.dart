import 'package:material_ui/material_ui.dart';

import '../domain/document.dart';
import '../domain/invoice_review.dart';
import '../domain/money.dart';
import 'settlement_badge.dart';

/// Une facture à examiner : son numéro, son total, son client, et un motif par
/// ligne. La même à l'accueil et dans « Factures à examiner ».
class InvoiceReviewTile extends StatelessWidget {
  const InvoiceReviewTile(
    this.review, {
    required this.confirmed,
    required this.onOpen,
    this.gapSeen = false,
    super.key,
  });

  final InvoiceReview review;

  /// Le serveur a confirmé les paiements de la facture. Sinon, la ligne dit ce
  /// que l'appareil connaît, sans le donner pour certain.
  final bool confirmed;
  final void Function(Document) onOpen;

  /// Tous les écarts de taux de la facture ont déjà été vus.
  final bool gapSeen;

  String _reason(ReviewReason reason) => switch (reason) {
    ReviewReason.overpaid =>
      'Payée en trop de '
          '${formatMoney(review.settlement.overpaidCents, review.invoice.currency)}'
          ' — à examiner',
    ReviewReason.mismatched =>
      'À vérifier : paiement imputé dans une autre devise que la facture'
          '$_reserve',
    ReviewReason.rateGap =>
      'Paiement à écart de taux — ${gapSeen ? 'déjà vu' : 'à examiner'}',
    ReviewReason.cancelledPaid => 'Facture annulée avec un paiement$_reserve',
  };

  /// Pour les motifs que la ligne du règlement ne couvre pas toujours : le
  /// paiement vient peut-être du cache, ou le serveur peut encore le refuser.
  String get _reserve => confirmed ? '' : ' (non confirmé)';

  /// Une facture annulée ne se règle plus ; sans rien d'imputé, il n'y a pas de
  /// règlement à dire.
  bool get _unsure =>
      !confirmed &&
      review.invoice.status != DocStatus.cancelled &&
      review.settlement.creditedCents > 0;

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
            if (_unsure)
              Text(settlementLabel(review.settlement, confirmed: false)),
            for (final r in review.reasons) Text(_reason(r)),
          ],
        ),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => onOpen(d),
      ),
    );
  }
}
