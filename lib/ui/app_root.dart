import 'package:material_ui/material_ui.dart';

import '../app.dart';
import '../data/auth_service.dart';
import '../data/member_session.dart';
import 'auth_gate.dart';
import 'home_shell.dart';
import 'join_page.dart';
import 'session_guard.dart';
import 'setup_page.dart';
import 'sign_in_page.dart';

const _msgRevoked =
    "Votre accès a été retiré. Fermez puis rouvrez l'application.";
const _msgNotConfigured = "Cette installation n'est pas encore configurée.";
const _msgUnreachable =
    'Impossible de joindre le service pour le moment. Vérifiez votre connexion.';

/// Efface comme `inner`, puis prévient (même si l'effacement échoue).
class _NotifyingWipe implements LocalWipe {
  _NotifyingWipe(this.inner, this.onDone);

  final LocalWipe inner;
  final VoidCallback onDone;

  @override
  Future<void> wipe() async {
    try {
      await inner.wipe();
    } finally {
      onDone();
    }
  }
}

/// Parcours complet : connexion (ou adhésion / première installation), puis
/// espace de la radio, garde de session et coquille selon les droits.
class AppRoot extends StatefulWidget {
  const AppRoot({required this.services, super.key});

  final AppServices services;

  @override
  State<AppRoot> createState() => _AppRootState();
}

class _AppRootState extends State<AppRoot> {
  /// Vrai tant qu'une page d'adhésion ou d'installation est ouverte : la
  /// connexion émise par la création du compte ne doit rien résoudre avant
  /// la fin de son parcours (la page reste montée, au-dessus, dans le
  /// Navigator).
  bool _flowOpen = false;

  /// Après effacement du cache local, la base locale est arrêtée jusqu'au
  /// redémarrage : on n'affiche plus qu'un avis neutre, sans aucun accès aux
  /// données, et l'écran de connexion reste inaccessible.
  bool _revoked = false;

  late final LocalWipe _wipe = _NotifyingWipe(widget.services.wipe, () {
    if (mounted) setState(() => _revoked = true);
  });

  Future<void> _openFlow(
    String title,
    Widget Function(VoidCallback onDone) page,
  ) async {
    final navigator = Navigator.of(context);
    setState(() => _flowOpen = true);
    await navigator.push(
      MaterialPageRoute<void>(
        builder: (routeContext) => Scaffold(
          appBar: AppBar(title: Text(title)),
          body: SafeArea(child: page(() => Navigator.of(routeContext).pop())),
        ),
      ),
    );
    if (mounted) setState(() => _flowOpen = false);
  }

  void _openJoin() => _openFlow(
    "Rejoindre l'équipe",
    (onDone) => JoinPage(
      auth: widget.services.auth,
      repo: widget.services.workspaces,
      onDone: onDone,
    ),
  );

  void _openSetup() => _openFlow(
    'Première installation',
    (onDone) => SetupPage(
      auth: widget.services.auth,
      repo: widget.services.workspaces,
      onDone: onDone,
    ),
  );

  @override
  Widget build(BuildContext context) {
    if (_revoked) {
      return const Scaffold(
        body: Center(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Text(_msgRevoked, textAlign: TextAlign.center),
          ),
        ),
      );
    }
    final s = widget.services;
    return AuthGate(
      auth: s.auth,
      signedOut: Scaffold(
        body: SafeArea(
          child: SignInPage(
            auth: s.auth,
            onJoin: _openJoin,
            onSetup: _openSetup,
          ),
        ),
      ),
      signedIn: (user) => _flowOpen
          ? const Scaffold(body: SizedBox.shrink())
          : _SignedIn(
              key: ValueKey(user.uid),
              user: user,
              services: s,
              wipe: _wipe,
            ),
    );
  }
}

/// Utilisateur connecté : trouve l'espace de la radio puis garde la session.
class _SignedIn extends StatefulWidget {
  const _SignedIn({
    required this.user,
    required this.services,
    required this.wipe,
    super.key,
  });

  final AuthUser user;
  final AppServices services;
  final LocalWipe wipe;

  @override
  State<_SignedIn> createState() => _SignedInState();
}

class _SignedInState extends State<_SignedIn> {
  late Future<String?> _workspaceId = widget.services.workspaces
      .currentWorkspaceId();

  Widget _message(String text, {VoidCallback? retry}) => Scaffold(
    body: Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(text, textAlign: TextAlign.center),
            const SizedBox(height: 16),
            if (retry != null) ...[
              FilledButton(onPressed: retry, child: const Text('Réessayer')),
              const SizedBox(height: 8),
            ],
            OutlinedButton(
              onPressed: widget.services.auth.signOut,
              child: const Text('Se déconnecter'),
            ),
          ],
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final s = widget.services;
    return FutureBuilder<String?>(
      future: _workspaceId,
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        }
        if (snap.hasError) {
          return _message(
            _msgUnreachable,
            retry: () => setState(
              () => _workspaceId = s.workspaces.currentWorkspaceId(),
            ),
          );
        }
        final ws = snap.data;
        if (ws == null) return _message(_msgNotConfigured);
        // Scaffold : fond et styles pour les états d'attente de la garde.
        return Scaffold(
          body: SessionGuard(
            session: s.session,
            auth: s.auth,
            wipe: widget.wipe,
            workspaceId: ws,
            user: widget.user,
            child: (me) => HomeShell(
              me: me,
              workspaceId: ws,
              auth: s.auth,
              organizations: s.organizations,
              team: s.team,
              workspaces: s.workspaces,
              link: s.link,
              pendingWrites: s.pendingWrites,
              pickImage: s.pickImage,
              pickDate: s.pickDate,
            ),
          ),
        );
      },
    );
  }
}
