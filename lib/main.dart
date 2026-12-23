import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app.dart';
import 'data/auth_service.dart';
import 'data/cash_services.dart';
import 'data/member_session.dart';
import 'data/organization_repository.dart';
import 'data/document_outbox.dart';
import 'data/outbox.dart';
import 'data/team_repository.dart';
import 'data/workspace_repository.dart';
import 'firebase_options.dart';
import 'startup.dart';
import 'ui/app_root.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final options = DefaultFirebaseOptions.currentPlatform;
  if (isPlaceholderOptions(options)) {
    runApp(const StartupProblemApp(message: msgNotLinked));
    return;
  }
  try {
    await Firebase.initializeApp(options: options);
  } catch (_) {
    runApp(const StartupProblemApp(message: msgStartFailed));
    return;
  }

  if (kIsWeb) {
    // Session durable sur le web : elle survit à la fermeture de l'onglet.
    // Attendue avant tout affichage pour que la connexion la respecte.
    try {
      await FirebaseAuth.instance.setPersistence(Persistence.LOCAL);
    } catch (_) {
      // Navigateur sans stockage durable : la session reste celle de l'onglet.
    }
  }

  final db = FirebaseFirestore.instance;
  // Cache hors ligne (déjà actif par défaut hors web) ; réglé avant tout accès.
  db.settings = const Settings(
    persistenceEnabled: true,
    webPersistentTabManager: kIsWeb ? WebPersistentMultipleTabManager() : null,
  );

  Outbox? outbox;
  DocumentOutbox? documentOutbox;
  try {
    final prefs = await SharedPreferences.getInstance();
    outbox = Outbox(prefs);
    documentOutbox = DocumentOutbox(prefs);
  } catch (_) {
    // Appareil sans mémoire durable : la caisse marche, sans suivi des refus
    // après un redémarrage. Pour les documents, l'écran avertit.
  }

  final cash = CashServices.fromFirestore(
    db,
    outbox: outbox,
    documentOutbox: documentOutbox,
  );
  runApp(
    LivreDeCaisseApp(
      home: AppRoot(
        services: AppServices(
          auth: FirebaseAuthService(),
          workspaces: WorkspaceRepository(db),
          session: FirestoreMemberSession(db),
          wipe: FirestoreLocalWipe(
            db,
            onWiped: cash.payments.forgetCancellations,
          ),
          organizations: OrganizationRepository(db),
          team: TeamRepository(db),
          cash: cash,
          link: linkStateStream,
          pendingWrites: () => cash.pendingWrites.count,
          waitForPendingWrites: db.waitForPendingWrites,
        ),
      ),
    ),
  );
}
