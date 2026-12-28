import 'dart:async';

import 'package:material_ui/material_ui.dart';

/// Demande avant de quitter un formulaire dont la saisie serait perdue. Vrai si
/// l'utilisateur l'abandonne ; [text] dit ce qui n'est pas fait.
Future<bool> confirmDiscard(
  BuildContext context, {
  String text = 'Ce que vous avez saisi ne sera pas enregistré.',
}) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Abandonner cette saisie ?'),
      content: Text(text),
      scrollable: true,
      actions: [
        TextButton(
          key: const Key('discard-keep'),
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Continuer la saisie'),
        ),
        FilledButton(
          key: const Key('discard-confirm'),
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Abandonner'),
        ),
      ],
    ),
  );
  return ok ?? false;
}

/// Autour d'une feuille ou d'une fenêtre qui se ferme en touchant à côté, en la
/// faisant glisser, par Échap ou par Retour : si [dirty] dit qu'une saisie
/// serait perdue, la question de [confirmDiscard] passe d'abord.
///
/// `Navigator.pop` n'est pas retenu : un bouton « Annuler » ferme sans question.
class DiscardGuard extends StatelessWidget {
  const DiscardGuard({required this.dirty, required this.child, super.key});

  final bool Function() dirty;
  final Widget child;

  Future<void> _leave(BuildContext context) async {
    if (dirty() && !await confirmDiscard(context)) return;
    if (context.mounted && (ModalRoute.of(context)?.isCurrent ?? false)) {
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: false,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) unawaited(_leave(context));
    },
    child: child,
  );
}
