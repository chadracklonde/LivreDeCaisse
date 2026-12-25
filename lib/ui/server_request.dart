import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'operation_form.dart' show operationErrorMessage, reportOperationFailure;
import 'text_dialog.dart';

const _minButton = ButtonStyle(
  minimumSize: WidgetStatePropertyAll(Size(64, 48)),
);

/// Suite d'une demande envoyée au serveur : elle reste affichée jusqu'à ce que
/// l'utilisateur la ferme.
typedef _Outcome = ({String text, bool pending, bool failed});

/// Demandes d'une fiche (annulation, correction, retrait…) qui ne sont pas dans
/// la file durable : une seule à la fois, et rien n'est dit fait avant la
/// réponse du serveur.
mixin ServerRequests<T extends StatefulWidget> on State<T> {
  _Outcome? _outcome;

  /// Début des clés de l'encart.
  String get requestKeyPrefix;

  /// Ce qui est à rouvrir pour vérifier : « ce reçu », « ce document ».
  String get requestTarget;

  bool get requestPending => _outcome?.pending ?? false;

  /// Pose la question [dialog] ; `null` si une demande attend déjà ou si la page
  /// n'est plus là.
  Future<A?> askRequest<A>(Widget dialog) async {
    if (requestPending || !(ModalRoute.of(context)?.isCurrent ?? true)) {
      return null;
    }
    final answer = await showDialog<A>(
      context: context,
      builder: (_) => dialog,
    );
    return mounted ? answer : null;
  }

  /// Envoie [write] et suit sa réponse à l'écran. La page quittée, un refus
  /// passe par les barres communes.
  void sendRequest(
    Future<void> write, {
    required String what,
    required String doneText,
    required String done,
    required String subject,
  }) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    setState(
      () => _outcome = (
        text:
            '$what, pas encore confirmée par le serveur. Hors ligne, la '
            "demande attend le réseau. Si vous fermez l'application, un refus "
            'ne vous sera pas signalé : rouvrez alors $requestTarget pour '
            'vérifier.',
        pending: true,
        failed: false,
      ),
    );
    void close(String text, {required bool failed}) {
      if (mounted) {
        setState(() => _outcome = (text: text, pending: false, failed: failed));
      }
    }

    unawaited(
      write.then<void>(
        (_) => close(doneText, failed: false),
        onError: (Object e) {
          if (mounted) {
            return close(
              operationErrorMessage(e, done: done, subject: subject),
              failed: true,
            );
          }
          reportOperationFailure(
            Future<void>.error(e),
            messenger,
            label: subject,
            done: done,
            subject: subject,
          );
        },
      ),
    );
  }

  /// L'encart de la dernière demande ; `null` s'il n'y en a pas.
  Widget? requestCard() {
    final o = _outcome;
    if (o == null) return null;
    return Semantics(
      liveRegion: true,
      child: Column(
        key: Key('$requestKeyPrefix-outcome'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          NoteBox('$requestKeyPrefix-outcome-text', o.text, warning: o.failed),
          if (!o.pending)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: TextButton(
                key: Key('$requestKeyPrefix-outcome-close'),
                style: _minButton,
                onPressed: () => setState(() => _outcome = null),
                child: const Text('Fermer ce message'),
              ),
            ),
        ],
      ),
    );
  }
}

/// Encart d'une fiche ; [textKey] est la clé de son texte.
class NoteBox extends StatelessWidget {
  const NoteBox(this.textKey, this.text, {this.warning = false, super.key});

  final String textKey, text;
  final bool warning;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: warning
              ? scheme.errorContainer
              : scheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Text(
            text,
            key: Key(textKey),
            style: TextStyle(
              color: warning
                  ? scheme.onErrorContainer
                  : scheme.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );
  }
}

/// Confirme le retrait ([withdrawn]) ou le rétablissement de la vérification
/// publique ; [text] dit ce que le public verra.
class WithdrawDialog extends StatelessWidget {
  const WithdrawDialog({
    required this.keyPrefix,
    required this.withdrawn,
    required this.text,
    super.key,
  });

  final String keyPrefix, text;
  final bool withdrawn;

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: Text(
      withdrawn ? 'Retirer de la vérification ?' : 'Rétablir la vérification ?',
    ),
    content: Text(text),
    actions: [
      TextButton(
        key: Key('$keyPrefix-no'),
        style: _minButton,
        onPressed: () => answerDialog(context, false),
        child: const Text('Ne rien changer'),
      ),
      FilledButton(
        key: Key('$keyPrefix-yes'),
        style: _minButton,
        onPressed: () => answerDialog(context, true),
        child: Text(withdrawn ? 'Retirer' : 'Rétablir'),
      ),
    ],
  );
}
