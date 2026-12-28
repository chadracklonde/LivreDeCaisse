import 'package:cloud_firestore/cloud_firestore.dart' show FirebaseException;
import 'package:intl/intl.dart' show NumberFormat;
import 'package:material_ui/material_ui.dart';

import '../data/operation_repository.dart' show OperationException;
import '../data/report_source.dart';
import '../domain/report.dart';

// Ce que les rapports et l'analyse partagent : demander avant une lecture
// coûteuse, la faire patienter, dire pourquoi elle échoue.

const _minButton = ButtonStyle(
  minimumSize: WidgetStatePropertyAll(Size(64, 48)),
);

/// Au-delà, la lecture de la caisse demande une confirmation (décision D7).
const _monthsWithoutWarning = 12;

/// Au-delà, la lecture de la caisse demande une confirmation : la limite
/// gratuite du jour est commune à toute la radio.
const _operationsWithoutWarning = 3000;

bool _isQuota(Object e) =>
    e is FirebaseException && e.code == 'resource-exhausted';

/// Pourquoi une lecture a échoué ; [quota] : la limite du jour est atteinte.
String readFailure(Object e, {required String quota, required String failed}) =>
    switch (e) {
      OperationException(:final messageFr) => messageFr,
      _ when _isQuota(e) => quota,
      FirebaseException(code: 'permission-denied') =>
        'Accès refusé par le serveur. Vérifiez vos droits sur ces livres.',
      _ => failed,
    };

/// Vrai si lire depuis [from] demande une confirmation.
bool isOldReading(DateTime from, DateTime today) => from.isBefore(
  DateTime.utc(today.year, today.month - _monthsWithoutWarning, today.day),
);

/// Demande avant de lire loin en arrière. [subject] : « Ce rapport ».
Future<bool> confirmOldReading(
  BuildContext context,
  String keyPrefix,
  String subject,
) => _confirm(
  context,
  '$keyPrefix-old',
  "$subject relit tout l'historique depuis cette date. Continuer ?",
);

/// Nombre d'opérations à faire confirmer avant de les lire ; `null` s'il est
/// raisonnable. Sans réponse du serveur, on lit sans demander ; la limite du
/// jour, elle, ressort.
Future<int?> operationsToConfirm(
  ReportSource reports,
  String workspaceId,
  List<String> bookIds,
  ReportPeriod period,
) async {
  final int count;
  try {
    count = await reports.countOperations(workspaceId, bookIds, period);
  } on Object catch (e) {
    if (_isQuota(e)) rethrow;
    return null;
  }
  return count > _operationsWithoutWarning ? count : null;
}

/// Demande avant de lire [count] opérations. [subject] : « Ce rapport ».
Future<bool> confirmManyOperations(
  BuildContext context,
  String keyPrefix,
  String subject,
  int count,
) {
  final shown = NumberFormat('#,##0', 'fr').format(count);
  return _confirm(
    context,
    '$keyPrefix-many',
    '$subject a $shown opérations à lire. Elles comptent dans la limite '
        'gratuite du jour, commune à toute la radio. Continuer ?',
  );
}

Future<bool> _confirm(
  BuildContext context,
  String keyPrefix,
  String question,
) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        content: Text(question),
        actions: [
          TextButton(
            key: Key('$keyPrefix-no'),
            style: _minButton,
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Annuler'),
          ),
          FilledButton(
            key: Key('$keyPrefix-yes'),
            style: _minButton,
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Continuer'),
          ),
        ],
      ),
    ) ??
    false;

/// Barre d'attente et ce qui est en cours.
class ReadProgress extends StatelessWidget {
  const ReadProgress(this.text, {super.key});

  static const reading =
      'Lecture en cours. Si le réseau est lent, elle peut durer une trentaine '
      'de secondes.';

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 16),
    child: Semantics(
      liveRegion: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const LinearProgressIndicator(),
          const SizedBox(height: 8),
          Text(text),
        ],
      ),
    ),
  );
}
