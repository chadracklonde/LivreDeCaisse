import 'package:material_ui/material_ui.dart';

import '../data/cash_services.dart';

/// Vrai si [uid] peut être déconnecté. La déconnexion efface les données de
/// l'appareil : s'il y reste peut-être des écritures non envoyées, on demande
/// d'abord. [workspaceId] nul : espace inconnu, ses documents ne sont pas cités.
Future<bool> confirmSignOut(
  BuildContext context, {
  required CashServices cash,
  required Future<void> Function() waitForPendingWrites,
  required String uid,
  required String? workspaceId,
}) async {
  final atRisk = await cash.pendingWrites.mayRemain(waitForPendingWrites);
  if (!context.mounted) return false;
  final outbox = cash.documents.outbox;
  var lost = 0, kept = 0;
  if (workspaceId != null) {
    lost = outbox.volatileFor(uid, workspaceId: workspaceId).length;
    kept = outbox
        .pendingFor(uid, workspaceId: workspaceId)
        .where(outbox.isKept)
        .length;
  }
  if (!atRisk && lost == 0) return true;
  final leave = await showDialog<bool>(
    context: context,
    builder: (_) => _SignOutDialog(
      unsent: atRisk,
      keptDocuments: kept,
      lostDocuments: lost,
    ),
  );
  return leave ?? false;
}

class _SignOutDialog extends StatelessWidget {
  const _SignOutDialog({
    required this.unsent,
    required this.keptDocuments,
    required this.lostDocuments,
  });

  /// Des écritures peuvent n'être encore que sur cet appareil.
  final bool unsent;

  /// Documents sans réponse du serveur dont la copie survit à la déconnexion.
  final int keptDocuments;

  /// Documents dont l'appareil n'a pas pu garder de copie.
  final int lostDocuments;

  String get _text => [
    if (unsent)
      keptDocuments + lostDocuments == 0
          ? "Des opérations n'ont pas encore été envoyées. Si vous vous "
                'déconnectez maintenant, elles seront perdues définitivement.'
          : "Des écritures n'ont pas encore été envoyées. Si vous vous "
                'déconnectez maintenant, les opérations non envoyées seront '
                'perdues définitivement.',
    if (keptDocuments == 1)
      '1 document sans réponse du serveur risque de ne pas partir, mais sa '
          'copie reste sur cet appareil : vous la retrouverez à votre '
          'prochaine connexion.',
    if (keptDocuments > 1)
      '$keptDocuments documents sans réponse du serveur risquent de ne pas '
          'partir, mais leur copie reste sur cet appareil : vous la '
          'retrouverez à votre prochaine connexion.',
    if (lostDocuments == 1)
      "1 document n'est pas gardé sur l'appareil et sera perdu : exportez "
          "son PDF avant de vous déconnecter.",
    if (lostDocuments > 1)
      "$lostDocuments documents ne sont pas gardés sur l'appareil et seront "
          'perdus : exportez leur PDF avant de vous déconnecter.',
  ].join('\n\n');

  @override
  Widget build(BuildContext context) {
    const style = ButtonStyle(
      minimumSize: WidgetStatePropertyAll(Size(64, 48)),
    );
    return AlertDialog(
      scrollable: true,
      title: const Text('Se déconnecter ?'),
      content: Text(_text),
      actions: [
        TextButton(
          style: style,
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('Me déconnecter quand même'),
        ),
        FilledButton(
          autofocus: true,
          style: style,
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Rester connecté'),
        ),
      ],
    );
  }
}
