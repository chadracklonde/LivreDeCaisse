import 'package:material_ui/material_ui.dart';

import '../pdf/pdf_inputs.dart';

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
/// même ».
Future<PdfInputs?> pdfInputsForExport(
  BuildContext context,
  PdfInputsSource source,
) async {
  var inputs = await source.current();
  while (!inputs.complete) {
    final text = [
      if (!inputs.profileComplete) _msgIncomplete,
      if (!inputs.paymentsConfirmed) msgPaymentsUnconfirmedExport,
    ].join('\n\n');
    if (!context.mounted) return null;
    final choice = await showDialog<_Export>(
      context: context,
      builder: (context) => AlertDialog(
        key: const Key('pdf-incomplete-dialog'),
        title: const Text('PDF incomplet'),
        content: Text(text),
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
