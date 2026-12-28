import 'package:material_ui/material_ui.dart';

import 'data/app_lock.dart';
import 'data/auth_service.dart';
import 'data/biometrics.dart';
import 'data/cash_services.dart';
import 'data/crash_reporter.dart';
import 'data/device_reminders.dart';
import 'data/member_session.dart';
import 'data/organization_repository.dart';
import 'data/team_repository.dart';
import 'data/update_check.dart';
import 'data/workspace_repository.dart';
import 'domain/link_state.dart';
import 'ui/lock_gate.dart' show BackGuard;
import 'ui/organization_page.dart' show PickImage;
import 'ui/team_page.dart' show PickDate;

/// Racine de l'application : thème, langue française et écran d'accueil fourni.
class LivreDeCaisseApp extends StatelessWidget {
  const LivreDeCaisseApp({required this.home, this.guard, super.key});

  final Widget home;

  /// Ce qui se pose au-dessus de toutes les pages : le verrou.
  final Widget Function(Widget child)? guard;

  /// Les transitions habituelles, sauf l'aperçu du geste Retour d'Android :
  /// chaque page l'écoute directement, même sous le verrou, et se fermerait.
  static final _transitions = PageTransitionsTheme(
    builders: {
      ...const PageTransitionsTheme().builders,
      TargetPlatform.android: const FadeForwardsPageTransitionsBuilder(),
    },
  );

  @override
  Widget build(BuildContext context) {
    final guard = this.guard;
    final app = MaterialApp(
      title: 'Livre de Caisse',
      theme: ThemeData(pageTransitionsTheme: _transitions),
      locale: const Locale('fr'),
      supportedLocales: const [Locale('fr')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      builder: guard == null ? null : (_, child) => guard(child!),
      home: home,
    );
    return BackGuard(child: app);
  }
}

/// Services dont dépend l'application. `main.dart` construit les vrais ;
/// les tests passent des doublures (aucune initialisation de Firebase).
class AppServices {
  const AppServices({
    required this.auth,
    required this.workspaces,
    required this.session,
    required this.wipe,
    required this.organizations,
    required this.team,
    required this.cash,
    required this.lock,
    required this.reminders,
    required this.link,
    required this.pendingWrites,
    required this.waitForPendingWrites,
    this.biometrics = const LocalAuthBiometrics(),
    this.updates,
    this.crashes,
    this.crashReports,
    this.pickImage,
    this.pickDate,
  });

  final AuthService auth;
  final WorkspaceRepository workspaces;
  final MemberSession session;
  final LocalWipe wipe;
  final OrganizationRepository organizations;
  final TeamRepository team;
  final CashServices cash;

  /// Code de l'application, sur cet appareil.
  final AppLock lock;
  final Biometrics biometrics;

  /// Rappels programmés sur cet appareil.
  final DeviceReminders reminders;

  /// Absent : aucune version n'est publiée pour cette plateforme.
  final UpdateCheck? updates;

  /// Absent en développement : rien n'est noté ni envoyé.
  final CrashReporter? crashes;

  /// Lecture des plantages, par le Directeur.
  final CrashReportRepository? crashReports;

  /// Fabriques : chaque bandeau s'abonne à son propre flux.
  final Stream<LinkState> Function() link;
  final Stream<int> Function() pendingWrites;

  /// Se termine quand tout ce qui attendait sur l'appareil est envoyé.
  final Future<void> Function() waitForPendingWrites;

  final PickImage? pickImage;
  final PickDate? pickDate;
}
