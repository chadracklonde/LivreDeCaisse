import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'app.dart';
import 'data/auth_service.dart';
import 'data/member_session.dart';
import 'data/organization_repository.dart';
import 'data/team_repository.dart';
import 'data/workspace_repository.dart';
import 'firebase_options.dart';
import 'ui/app_root.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);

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

  runApp(
    LivreDeCaisseApp(
      home: AppRoot(
        services: AppServices(
          auth: FirebaseAuthService(),
          workspaces: WorkspaceRepository(db),
          session: FirestoreMemberSession(db),
          wipe: FirestoreLocalWipe(db),
          organizations: OrganizationRepository(db),
          team: TeamRepository(db),
          link: linkStateStream,
          // Aucune saisie comptable avant le plan 2 : rien en attente à compter.
          pendingWrites: () => Stream<int>.value(0),
        ),
      ),
    ),
  );
}
