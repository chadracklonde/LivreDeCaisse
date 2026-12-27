import 'package:material_ui/material_ui.dart';

import 'data/app_lock.dart';
import 'data/auth_service.dart';
import 'data/cash_services.dart';
import 'data/member_session.dart';
import 'data/organization_repository.dart';
import 'data/team_repository.dart';
import 'data/workspace_repository.dart';
import 'domain/link_state.dart';
import 'ui/organization_page.dart' show PickImage;
import 'ui/team_page.dart' show PickDate;

/// Racine de l'application : thème, langue française et écran d'accueil fourni.
class LivreDeCaisseApp extends StatelessWidget {
  const LivreDeCaisseApp({required this.home, super.key});

  final Widget home;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Livre de Caisse',
      locale: const Locale('fr'),
      supportedLocales: const [Locale('fr')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: home,
    );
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
    required this.link,
    required this.pendingWrites,
    required this.waitForPendingWrites,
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

  /// Fabriques : chaque bandeau s'abonne à son propre flux.
  final Stream<LinkState> Function() link;
  final Stream<int> Function() pendingWrites;

  /// Se termine quand tout ce qui attendait sur l'appareil est envoyé.
  final Future<void> Function() waitForPendingWrites;

  final PickImage? pickImage;
  final PickDate? pickDate;
}
