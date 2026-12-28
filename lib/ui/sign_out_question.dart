import 'package:material_ui/material_ui.dart';

import '../data/cash_services.dart';
import '../data/outbox.dart';

/// Vrai si [uid] peut être déconnecté. La déconnexion efface les données de
/// l'appareil : s'il y reste peut-être des écritures non envoyées, on demande
/// d'abord. [workspaceId] nul : espace inconnu, ses documents ne sont pas cités.
///
/// [deleting] : le compte sera supprimé ensuite. Ce que l'appareil garderait
/// pour sa prochaine connexion est alors perdu aussi.
Future<bool> confirmSignOut(
  BuildContext context, {
  required CashServices cash,
  required Future<void> Function() waitForPendingWrites,
  required String uid,
  required String? workspaceId,
  bool deleting = false,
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
  if (deleting) {
    final refused = [
      for (final e in cash.outbox?.refused ?? const <OutboxEntry>[])
        if (e.byUid == uid) e,
    ].length;
    final documents = {
      if (workspaceId != null)
        for (final e in [
          ...outbox.pendingFor(uid, workspaceId: workspaceId),
          ...outbox.volatileFor(uid, workspaceId: workspaceId),
          ...outbox.refusedFor(uid, workspaceId: workspaceId),
        ])
          e.docId,
    }.length;
    if (!atRisk && refused == 0 && documents == 0) return true;
    final delete = await showDialog<bool>(
      context: context,
      builder: (_) =>
          _DeleteDialog(unsent: atRisk, refused: refused, documents: documents),
    );
    return delete ?? false;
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
  Widget build(BuildContext context) => _LeaveDialog(
    title: 'Se déconnecter ?',
    text: _text,
    leave: 'Me déconnecter quand même',
    stay: 'Rester connecté',
  );
}

class _DeleteDialog extends StatelessWidget {
  const _DeleteDialog({
    required this.unsent,
    required this.refused,
    required this.documents,
  });

  final bool unsent;

  /// Saisies refusées ou à vérifier, et documents sans réponse ou refusés, dont
  /// la seule trace est sur cet appareil.
  final int refused, documents;

  @override
  Widget build(BuildContext context) => _LeaveDialog(
    title: 'Des saisies seront perdues',
    text: [
      if (unsent)
        "Des écritures n'ont pas encore été envoyées. Si vous supprimez votre "
            'compte maintenant, elles seront perdues définitivement.',
      if (refused == 1)
        '1 saisie refusée ou à vérifier ne se lira plus : notez-la avant de '
            'continuer.',
      if (refused > 1)
        '$refused saisies refusées ou à vérifier ne se liront plus : notez-les '
            'avant de continuer.',
      if (documents == 1)
        "1 document que le serveur n'a pas enregistré ne s'ouvrira plus : "
            'exportez son PDF avant de continuer.',
      if (documents > 1)
        "$documents documents que le serveur n'a pas enregistrés ne "
            "s'ouvriront plus : exportez leur PDF avant de continuer.",
    ].join('\n\n'),
    leave: 'Supprimer quand même',
    stay: 'Garder mon compte',
  );
}

/// Rend `true` pour partir quand même.
class _LeaveDialog extends StatelessWidget {
  const _LeaveDialog({
    required this.title,
    required this.text,
    required this.leave,
    required this.stay,
  });

  final String title, text, leave, stay;

  @override
  Widget build(BuildContext context) {
    const style = ButtonStyle(
      minimumSize: WidgetStatePropertyAll(Size(64, 48)),
    );
    return AlertDialog(
      scrollable: true,
      title: Text(title),
      content: Text(text),
      actions: [
        TextButton(
          style: style,
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(leave),
        ),
        FilledButton(
          autofocus: true,
          style: style,
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(stay),
        ),
      ],
    );
  }
}
