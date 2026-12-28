import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app.dart';
import 'data/app_lock.dart';
import 'data/auth_service.dart';
import 'data/biometrics.dart';
import 'data/cash_services.dart';
import 'data/crash_reporter.dart';
import 'data/device_reminders.dart';
import 'data/member_session.dart';
import 'data/organization_repository.dart';
import 'data/document_outbox.dart';
import 'data/outbox.dart';
import 'data/reminder_source.dart';
import 'data/team_repository.dart';
import 'data/update_check.dart';
import 'data/workspace_repository.dart';
import 'firebase_options.dart';
import 'startup.dart';
import 'ui/app_root.dart';
import 'ui/lock_gate.dart';

void main() {
  // Rien n'est noté ni envoyé pendant le développement.
  final crashes = switch (currentAppPlatform()) {
    final platform? when kReleaseMode => CrashReporter(
      platform: platform,
      db: () => FirebaseFirestore.instance,
    ),
    _ => null,
  };
  startCaught(crashes, () => _start(crashes));
}

Future<void> _start(CrashReporter? crashes) async {
  WidgetsFlutterBinding.ensureInitialized();
  // Avant tout le reste, Firebase compris.
  if (crashes != null) installCrashHandlers(crashes);
  final options = DefaultFirebaseOptions.currentPlatform;
  if (isPlaceholderOptions(options)) {
    runApp(const StartupProblemApp(message: msgNotLinked));
    return;
  }
  try {
    await Firebase.initializeApp(options: options);
  } catch (e, stack) {
    crashes?.record(e, stack);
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
  final auth = FirebaseAuthService();
  final lock = AppLock();
  const biometrics = LocalAuthBiometrics();
  runApp(
    LivreDeCaisseApp(
      guard: (child) => LockLayer(
        auth: auth,
        lock: lock,
        biometrics: biometrics,
        child: child,
      ),
      home: AppRoot(
        services: AppServices(
          auth: auth,
          workspaces: WorkspaceRepository(db),
          session: FirestoreMemberSession(db),
          wipe: FirestoreLocalWipe(db, onWiped: cash.onWiped),
          organizations: OrganizationRepository(db),
          team: TeamRepository(db),
          cash: cash,
          lock: lock,
          biometrics: biometrics,
          reminders: DeviceReminders(
            source: ReminderSource.of(cash),
            platform: const LocalNotifications(),
          ),
          updates: switch (currentAppPlatform()) {
            final platform? => UpdateCheck(platform: platform),
            null => null,
          },
          crashes: crashes,
          crashReports: CrashReportRepository(db),
          link: linkStateStream,
          pendingWrites: () => cash.pendingWrites.count,
          waitForPendingWrites: db.waitForPendingWrites,
        ),
      ),
    ),
  );
}
