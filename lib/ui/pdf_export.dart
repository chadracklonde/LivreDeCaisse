import 'package:material_ui/material_ui.dart';

import '../domain/document.dart';
import '../domain/receipt.dart';
import '../pdf/pdf_inputs.dart';
import '../pdf/qr_box.dart';
import '../pdf/seal_choice.dart';

/// N'annonce le cachet et les signatures que s'ils sont demandés.
String _incompleteText(SealChoice seals) {
  final parts = [
    'adresse',
    'signataires',
    if (seals.stamp) 'cachet',
    if (seals.signatures) 'signatures',
    'mention de signature…',
  ].join(', ');
  return "Une partie du profil de la radio ou des réglages n'a pas pu être lue "
      "($parts). Le PDF risque d'en manquer. Réessayez, ou exportez-le tel "
      'quel.';
}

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
      if (!inputs.profileComplete) _incompleteText(inputs.seals),
      if (!inputs.paymentsConfirmed) msgPaymentsUnconfirmedExport,
      if (!inputs.profileComplete) ?consequence,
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
) => _confirmedForExport(
  context,
  read,
  qrOf: (e) => e.qr,
  keyPrefix: 'receipt-provisional',
  question: (e) => e.receipt.isActive
      ? (
          title: 'Reçu non confirmé',
          text: _msgReceiptProvisional,
          anyway: 'Exporter en provisoire',
        )
      : (
          title: 'Annulation non confirmée',
          text: _msgCancelUnconfirmed,
          anyway: 'Exporter quand même',
        ),
);

/// Un document à exporter et l'état de son code, lus ensemble.
typedef DocumentExport = ({Document document, QrState qr});

const _msgDocumentUnconfirmed =
    "Ce document n'a pas pu être confirmé par le serveur : le PDF sort sans "
    'code QR.';
const _msgDocumentCancelUnconfirmed =
    "L'annulation de ce document n'a pas pu être confirmée par le serveur : le "
    'PDF sort sans code QR.';

/// Le document à exporter, ou `null` si l'utilisateur renonce : tant que le
/// serveur ne l'a pas confirmé, il choisit entre « Réessayer » et « Exporter
/// sans code QR ». [read] : comme pour [receiptForExport].
Future<DocumentExport?> documentForExport(
  BuildContext context,
  Future<DocumentExport> Function({bool retry}) read,
) => _confirmedForExport(
  context,
  read,
  qrOf: (e) => e.qr,
  keyPrefix: 'document-unconfirmed',
  question: (e) => e.document.status == DocStatus.cancelled
      ? (
          title: 'Annulation non confirmée',
          text: _msgDocumentCancelUnconfirmed,
          anyway: 'Exporter sans code QR',
        )
      : (
          title: 'Document non confirmé',
          text: _msgDocumentUnconfirmed,
          anyway: 'Exporter sans code QR',
        ),
);

Future<T?> _confirmedForExport<T extends Object>(
  BuildContext context,
  Future<T> Function({bool retry}) read, {
  required QrState Function(T) qrOf,
  required String keyPrefix,
  required ({String title, String text, String anyway}) Function(T) question,
}) async {
  var current = await read();
  while (qrOf(current) == QrState.unconfirmed) {
    if (!context.mounted) return null;
    final q = question(current);
    final choice = await showDialog<_Export>(
      context: context,
      builder: (context) => AlertDialog(
        key: Key('$keyPrefix-dialog'),
        title: Text(q.title),
        content: Text(q.text),
        scrollable: true,
        actions: [
          TextButton(
            key: Key('$keyPrefix-cancel'),
            style: _minButton,
            onPressed: () => Navigator.of(context).pop(_Export.cancel),
            child: const Text('Annuler'),
          ),
          TextButton(
            key: Key('$keyPrefix-export'),
            style: _minButton,
            onPressed: () => Navigator.of(context).pop(_Export.anyway),
            child: Text(q.anyway),
          ),
          FilledButton(
            key: Key('$keyPrefix-retry'),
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
