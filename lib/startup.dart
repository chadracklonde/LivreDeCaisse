import 'package:firebase_core/firebase_core.dart' show FirebaseOptions;
import 'package:material_ui/material_ui.dart';

import 'app.dart';

const msgNotLinked =
    "Application non configurée : le projet n'a pas encore été relié. "
    "Contactez l'administrateur.";
const msgStartFailed =
    "L'application n'a pas pu démarrer. Fermez-la puis rouvrez-la ; "
    "si le problème persiste, contactez l'administrateur.";

/// Vrai si les options de connexion au service sont les valeurs provisoires
/// (fichier pas encore généré) ou vides.
bool isPlaceholderOptions(FirebaseOptions o) {
  bool bad(String v) => v.trim().isEmpty || v.contains('REPLACE_ME');
  return bad(o.apiKey) ||
      bad(o.appId) ||
      bad(o.projectId) ||
      bad(o.messagingSenderId);
}

/// Écran unique quand l'application ne peut pas démarrer (aucun détail
/// technique affiché).
class StartupProblemApp extends StatelessWidget {
  const StartupProblemApp({required this.message, super.key});

  final String message;

  @override
  Widget build(BuildContext context) {
    return LivreDeCaisseApp(
      home: Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text(message, textAlign: TextAlign.center),
          ),
        ),
      ),
    );
  }
}
