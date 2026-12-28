import 'categories.dart';
import 'document.dart';
import 'document_report.dart';
import 'money.dart';
import 'operation.dart';
import 'report.dart';

// Phrases et lignes d'un rapport, communes au PDF, à Excel et au CSV.

/// Phrase en tête d'un rapport de pièces dont les lectures ne sont pas sûres.
const reportPartialNotice =
    "Rapport incomplet : certaines données n'étaient pas confirmées par le "
    'serveur.';

/// La même pour la caisse : l'ouverture se déduit de tout ce qui a suivi, une
/// opération manquante fausse donc tous les soldes.
const cashPartialNotice =
    "Rapport incomplet : certaines données n'étaient pas confirmées par le "
    'serveur et les soldes peuvent être faux.';

/// Heure de la lecture ; [at] est déjà à l'heure de l'appareil.
String readAtNotice(DateTime at) {
  String two(int n) => n.toString().padLeft(2, '0');
  return 'Lu le ${formatDay(at)} à ${two(at.hour)}:${two(at.minute)}';
}

/// Titre du total de [count] livres : ceux du rapport, pas forcément tous ceux
/// de la radio.
String booksTotalTitle(int count) => 'TOTAL DES $count LIVRES';

const cashReportTitle = 'RAPPORT DE CAISSE';
const documentReportTitle = 'RAPPORT DES FACTURES ET DES REÇUS';

const bookPartialNotice = 'Livre incomplet : des opérations peuvent manquer.';
const totalPartialNotice = 'Total incomplet : des opérations peuvent manquer.';
const noOperationNotice = 'Aucune opération sur cette période.';
const zeroBalanceNotice = 'Solde nul, sans mouvement.';
const cancelledReceiptsNotice = 'Les reçus annulés ne sont pas dans le total.';

/// Nombre d'opérations supprimées. Déplacer une opération la supprime ici et la
/// recrée dans l'autre livre.
String deletedNotice(int count) => count == 1
    ? "1 opération supprimée ou déplacée dans un autre livre n'est pas comptée "
          'ici.'
    : '$count opérations supprimées ou déplacées dans un autre livre ne sont '
          'pas comptées ici.';

String noInvoiceNotice({required bool partial}) => partial
    ? 'Rapport incomplet : des factures peuvent manquer.'
    : 'Aucune facture sur cette période.';

String noReceiptNotice({required bool partial}) => partial
    ? 'Rapport incomplet : des reçus peuvent manquer.'
    : 'Aucun reçu sur cette période.';

/// Une ligne de totaux : son montant dans une devise.
typedef TotalLine<T> = ({String label, int Function(T) cents, bool bold});

/// Totaux de caisse, signés pour que la colonne s'additionne.
final List<TotalLine<CurrencyTotals>> cashTotalLines = [
  (label: "Solde d'ouverture", cents: (t) => t.openingCents, bold: true),
  (label: 'Entrées', cents: (t) => t.incomeCents, bold: false),
  (label: 'Sorties', cents: (t) => -t.expenseCents, bold: false),
  (label: 'Transferts reçus', cents: (t) => t.transferInCents, bold: false),
  (label: 'Transferts envoyés', cents: (t) => -t.transferOutCents, bold: false),
  (
    label: 'Changes',
    cents: (t) => t.changeInCents - t.changeOutCents,
    bold: false,
  ),
  (label: 'Solde de clôture', cents: (t) => t.closingCents, bold: true),
];

final List<TotalLine<({int invoiced, int paid, int due})>> invoiceTotalLines = [
  (label: 'Facturé', cents: (t) => t.invoiced, bold: false),
  (label: 'Payé', cents: (t) => t.paid, bold: false),
  (label: 'Reste à payer', cents: (t) => t.due, bold: true),
];

/// Effet d'une opération sur une devise, sans signe, et solde juste après.
typedef ReportMove = ({
  Currency currency,
  int cents,
  bool isEntry,
  int balanceCents,
});

/// Un mouvement par devise touchée : un change en a deux.
List<ReportMove> movesOf(ReportRow row) {
  final op = row.op;
  return [
    for (final c in [op.currency, ?op.toCurrency])
      if (op.effectCents(c) case final effect)
        (
          currency: c,
          cents: effect.abs(),
          isEntry: effect > 0 || effect == 0 && op.kind == OpKind.entree,
          balanceCents: c == Currency.usd
              ? row.balanceUsdCents
              : row.balanceCdfCents,
        ),
  ];
}

/// Catégorie d'une opération, ou « Transfert » ou « Change ». Une catégorie
/// inconnue (d'une version future) ne bloque pas le rapport.
String operationTag(Operation op) {
  if (op.transferId != null) return 'Transfert';
  if (op.kind == OpKind.change) return 'Change';
  return categories
      .firstWhere(
        (c) => c.id == op.categoryId,
        orElse: () => categoryById('autre'),
      )
      .labelFr;
}

/// État d'une facture ; [alert] s'il change la lecture de ses montants.
({String label, bool alert}) invoiceState(InvoiceRow row) {
  final InvoiceRow(:invoice, :settlement) = row;
  if (invoice.status == DocStatus.cancelled) {
    return (label: invoice.status.labelFor(invoice.type), alert: true);
  }
  return settlement.mismatched
      ? (label: 'À vérifier', alert: true)
      : (label: settlement.status.labelFr, alert: false);
}

/// Ce qu'il faut savoir pour bien lire les totaux des factures.
List<({String text, bool warning})> invoiceNotices(DocumentReport report) {
  final counted = [
    for (final r in report.invoices)
      if (r.invoice.status != DocStatus.cancelled) r.settlement,
  ];
  final toCheck = counted
      .where((s) => s.mismatched && s.remainingCents > 0)
      .length;
  return [
    if (toCheck > 0)
      // Même phrase que sur l'accueil et « À encaisser ».
      (
        text: toCheck == 1
            ? '1 facture à vérifier est comptée pour tout son reste : un '
                  "paiement n'y est pas imputé."
            : '$toCheck factures à vérifier sont comptées pour tout leur '
                  "reste : un paiement n'y est pas imputé.",
        warning: true,
      ),
    if (counted.any((s) => s.overpaidCents > 0))
      (
        text:
            '« Payé » comprend un trop-perçu, qui ne réduit pas le reste des '
            'autres factures.',
        warning: false,
      ),
    if (counted.length < report.invoices.length)
      (
        text: 'Les factures annulées ne sont pas dans les totaux.',
        warning: false,
      ),
    (
      text:
          'Paiements connus à la sortie du rapport, même encaissés après la '
          'période.',
      warning: false,
    ),
  ];
}
