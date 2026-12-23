import 'package:material_ui/material_ui.dart';

import '../domain/money.dart';
import '../domain/settlement.dart';
import 'documents_page.dart' show DocBadge;

/// Pastille du règlement d'une facture, à la place de `StatusBadge` ; une
/// facture annulée garde la sienne. [overdue] (`isOverdue`) ajoute « En
/// retard ».
class SettlementBadge extends StatelessWidget {
  const SettlementBadge(
    this.settlement, {
    required this.docId,
    this.overdue = false,
    super.key,
  });

  final Settlement settlement;
  final String docId;
  final bool overdue;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (bg, fg) = switch (settlement.status) {
      SettlementStatus.paid => (
        scheme.secondaryContainer,
        scheme.onSecondaryContainer,
      ),
      SettlementStatus.partial || SettlementStatus.unpaid => (
        scheme.tertiaryContainer,
        scheme.onTertiaryContainer,
      ),
    };
    return Wrap(
      key: Key('settlement-badge-$docId'),
      spacing: 8,
      runSpacing: 4,
      children: [
        DocBadge(settlement.status.labelFr, background: bg, foreground: fg),
        if (overdue)
          DocBadge(
            'En retard',
            background: scheme.errorContainer,
            foreground: scheme.onErrorContainer,
            icon: Icons.schedule,
          ),
      ],
    );
  }
}

/// Pastille d'une facture payée en trop : à examiner, ou acceptée en avoir.
/// Rien sans trop-perçu. [currency] est la devise de la facture.
class OverpaidBadge extends StatelessWidget {
  const OverpaidBadge(
    this.settlement,
    this.currency, {
    required this.docId,
    super.key,
  });

  final Settlement settlement;
  final Currency currency;
  final String docId;

  @override
  Widget build(BuildContext context) {
    if (settlement.overpaidCents == 0) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final amount = formatMoney(settlement.overpaidCents, currency);
    final review = settlement.excessToReview;
    return DocBadge(
      review
          ? 'Payé en trop de $amount — à examiner'
          : 'Trop-perçu (avoir) : $amount',
      key: Key('overpaid-badge-$docId'),
      background: review
          ? scheme.errorContainer
          : scheme.surfaceContainerHighest,
      foreground: review ? scheme.onErrorContainer : scheme.onSurfaceVariant,
      icon: review ? Icons.warning_amber : null,
    );
  }
}
