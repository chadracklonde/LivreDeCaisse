import 'dart:async';

import 'package:firebase_core/firebase_core.dart' show FirebaseOptions;
import 'package:flutter/foundation.dart' show PlatformDispatcher, kIsWeb;
import 'package:material_ui/material_ui.dart';

import 'app.dart';
import 'data/crash_reporter.dart';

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

/// Note dans [crashes] toute erreur que personne n'a attendue, sans rien changer
/// à ce qui l'affichait.
void installCrashHandlers(CrashReporter crashes) {
  final show = FlutterError.onError;
  FlutterError.onError = (details) {
    show?.call(details);
    // `silent` : prévue par le programme, comme une image illisible.
    if (details.silent) return;
    crashes.record(details.exception, details.stack ?? StackTrace.empty);
  };
  final dispatcher = PlatformDispatcher.instance;
  final before = dispatcher.onError;
  dispatcher.onError = (error, stack) {
    crashes.record(error, stack);
    // Faux : le système l'affiche dans son journal, comme sans nous.
    return before?.call(error, stack) ?? false;
  };
}

/// Lance [start], en notant aussi dans [crashes] les erreurs que personne n'a
/// attendues sur le site : Flutter n'y appelle jamais
/// `PlatformDispatcher.onError`. Elles s'affichent ensuite comme sans nous.
void startCaught(
  CrashReporter? crashes,
  Future<void> Function() start, {
  bool isWeb = kIsWeb,
}) {
  if (crashes == null || !isWeb) {
    unawaited(start());
    return;
  }
  final outside = Zone.current;
  runZonedGuarded(() => unawaited(start()), (error, stack) {
    crashes.record(error, stack);
    outside.handleUncaughtError(error, stack);
  });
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
