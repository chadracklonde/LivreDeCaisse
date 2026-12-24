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
