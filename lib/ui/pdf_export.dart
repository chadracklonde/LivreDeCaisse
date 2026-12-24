import 'package:material_ui/material_ui.dart';

import '../domain/receipt.dart';
import '../pdf/pdf_inputs.dart';
import '../pdf/qr_box.dart';

const _msgIncomplete =
    "Une partie du profil de la radio ou des réglages n'a pas pu être lue "
    '(adresse, signataires, cachet, mention de signature…). Le PDF risque '
    "d'en manquer. Réessayez, ou exportez-le tel quel.";

/// Dit d'un aperçu ou d'un PDF dont les paiements ne sont pas confirmés.
const msgPaymentsUnconfirmedExport =
    'Les paiements ne sont pas confirmés : le PDF sort sans les paiements ni '
    'le reste à payer.';

const _minButton = ButtonStyle(
  minimumSize: WidgetStatePropertyAll(Size(64, 48)),
);

enum _Export { cancel, anyway, retry }

/// Les données d'un PDF à exporter, ou `null` si l'utilisateur renonce : quand
/// une lecture manque, il choisit entre « Réessayer » et « Exporter quand
/// même ». [consequence] dit, s'il y a lieu, ce que devient alors le PDF.
Future<PdfInputs?> pdfInputsForExport(
  BuildContext context,
  PdfInputsSource source, {
  String? consequence,
}) async {
  var inputs = await source.current();
  while (!inputs.complete) {
    final text = [
      if (!inputs.profileComplete) _msgIncomplete,
      if (!inputs.paymentsConfirmed) msgPaymentsUnconfirmedExport,
      ?consequence,
    ].join('\n\n');
    if (!context.mounted) return null;
    final choice = await showDialog<_Export>(
      context: context,
      builder: (context) => AlertDialog(
        key: const Key('pdf-incomplete-dialog'),
        title: const Text('PDF incomplet'),
        content: Text(text),
        scrollable: true,
        actions: [
          TextButton(
            key: const Key('pdf-incomplete-cancel'),
            style: _minButton,
            onPressed: () => Navigator.of(context).pop(_Export.cancel),
            child: const Text('Annuler'),
          ),
          TextButton(
            key: const Key('pdf-anyway'),
            style: _minButton,
            onPressed: () => Navigator.of(context).pop(_Export.anyway),
            child: const Text('Exporter quand même'),
          ),
          FilledButton(
            key: const Key('pdf-retry'),
            style: _minButton,
            onPressed: () => Navigator.of(context).pop(_Export.retry),
            child: const Text('Réessayer'),
          ),
        ],
      ),
    );
    switch (choice) {
      case _Export.anyway:
        // Ce que l'on sait à l'instant de la confirmation : le profil a pu
        // arriver pendant que le dialogue était ouvert.
        return source.snapshot;
      case _Export.retry:
        inputs = await source.current(retry: true);
      case _Export.cancel || null:
        return null;
    }
  }
  return inputs;
}

/// Un reçu à exporter et l'état de son code, lus ensemble.
typedef ReceiptExport = ({Receipt receipt, QrState qr});

const _msgReceiptProvisional =
    "Ce reçu n'a pas pu être confirmé par le serveur. Le PDF sortira "
    '« PROVISOIRE », sans code QR, cachet ni signature.';

/// Un reçu annulé n'est jamais « PROVISOIRE » (voir `receiptWatermarks`).
const _msgCancelUnconfirmed =
    "L'annulation de ce reçu n'a pas pu être confirmée par le serveur. Le "
    'PDF sortira « ANNULÉ », sans code QR, cachet ni signature.';

/// Le reçu à exporter, ou `null` si l'utilisateur renonce : tant que le serveur
/// ne l'a pas confirmé, il choisit entre « Réessayer » et « Exporter en
/// provisoire ». [read] lit le reçu et son état ; `retry` demande une nouvelle
/// lecture.
Future<ReceiptExport?> receiptForExport(
  BuildContext context,
  Future<ReceiptExport> Function({bool retry}) read,
) async {
  var current = await read();
  while (current.qr == QrState.unconfirmed) {
    if (!context.mounted) return null;
    final active = current.receipt.isActive;
    final choice = await showDialog<_Export>(
      context: context,
      builder: (context) => AlertDialog(
        key: const Key('receipt-provisional-dialog'),
        title: Text(active ? 'Reçu non confirmé' : 'Annulation non confirmée'),
        content: Text(active ? _msgReceiptProvisional : _msgCancelUnconfirmed),
        scrollable: true,
        actions: [
          TextButton(
            key: const Key('receipt-provisional-cancel'),
            style: _minButton,
            onPressed: () => Navigator.of(context).pop(_Export.cancel),
            child: const Text('Annuler'),
          ),
          TextButton(
            key: const Key('receipt-provisional-export'),
            style: _minButton,
            onPressed: () => Navigator.of(context).pop(_Export.anyway),
            child: Text(
              active ? 'Exporter en provisoire' : 'Exporter quand même',
            ),
          ),
          FilledButton(
            key: const Key('receipt-provisional-retry'),
            style: _minButton,
            onPressed: () => Navigator.of(context).pop(_Export.retry),
            child: const Text('Réessayer'),
          ),
        ],
      ),
    );
    switch (choice) {
      case _Export.anyway:
        return current;
      case _Export.retry:
        current = await read(retry: true);
      case _Export.cancel || null:
        return null;
    }
  }
  return current;
}
