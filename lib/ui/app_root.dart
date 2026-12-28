import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';

import '../app.dart';
import '../data/app_lock.dart';
import '../data/auth_service.dart';
import '../data/device_reminders.dart';
import '../data/member_session.dart';
import 'account_flow.dart';
import 'auth_gate.dart';
import 'brand_logo.dart';
import 'claim_invite_page.dart';
import 'delete_account_page.dart';
import 'home_shell.dart';
import 'join_page.dart';
import 'lock_gate.dart';
import 'session_guard.dart';
import 'setup_page.dart';
import 'sign_in_page.dart';
import 'sign_out_question.dart';

const _msgRevoked =
    "Votre accès a été retiré. Fermez puis rouvrez l'application.";
const _msgSignedOut =
    "Vous êtes déconnecté. Fermez puis rouvrez l'application pour vous reconnecter.";
const _msgSigningOut = 'Déconnexion en cours…';
const _msgDeleting = 'Effacement des données de cet appareil…';
const _msgDeleted =
    'Votre compte est supprimé, et les données de la radio sont effacées de cet '
    "appareil. Vous pouvez fermer l'application.";
String _msgDeletedNotWiped({required bool isWeb}) =>
    "Votre compte est supprimé, mais des données n'ont pas pu être effacées de "
    'cet appareil. ${isWeb ? "Fermez les autres onglets de l'application, puis "
              'réessayez. Sinon, effacez les données de ce site dans les réglages '
              'du navigateur.' : 'Réessayez. Sinon, effacez les données de '
              "l'application dans les réglages de l'appareil."}';
const _msgNotSignedOut =
    'Les données ont été effacées de cet appareil, mais la déconnexion '
    "n'a pas abouti.";
const _msgNotWipedNorSignedOut =
    "Des données n'ont pas pu être effacées de cet appareil, et la déconnexion "
    "n'a pas abouti.";
String _msgNotWiped({required bool isWeb}) =>
    "Déconnecté, mais des données n'ont pas pu être effacées de cet appareil. "
    '${_beforeRetry(isWeb: isWeb)}, puis reconnectez-vous et '
    'déconnectez-vous.';
String _msgRevokedNotWiped({required bool isWeb}) =>
    "Votre accès a été retiré, mais des données n'ont pas pu être effacées de "
    'cet appareil. ${_beforeRetry(isWeb: isWeb)}, puis reconnectez-vous : '
    "l'effacement sera tenté de nouveau.";
String _beforeRetry({required bool isWeb}) => isWeb
    ? "Fermez les autres onglets de l'application"
    : "Fermez puis rouvrez l'application";

/// Au-delà, l'effacement est tenu pour échoué : la déconnexion n'attend plus.
const _wipeTimeout = Duration(seconds: 10);
const _msgCodeKept =
    "Le code n'a pas pu être retiré de cet appareil. S'il vous est demandé de "
    'nouveau, touchez encore « Code oublié ».';
const _msgUnreachable =
    'Impossible de joindre le service pour le moment. Vérifiez votre connexion.';

/// Efface comme `inner`, puis prévient, en disant si l'effacement a réussi. Un
/// effacement qui ne finit pas est un échec.
class _NotifyingWipe implements LocalWipe {
  _NotifyingWipe(this.inner, this.onDone);

  final LocalWipe inner;
  final void Function({required bool erased}) onDone;

  @override
  Future<void> wipe() async {
    var erased = false;
    try {
      await inner.wipe().timeout(_wipeTimeout);
      erased = true;
    } finally {
      onDone(erased: erased);
    }
  }
}

/// Efface comme `inner`, et retire les rappels programmés sur l'appareil, même
/// si l'effacement échoue.
class _WipeWithReminders implements LocalWipe {
  _WipeWithReminders(this.inner, this.reminders);

  final LocalWipe inner;
  final DeviceReminders reminders;

  @override
  Future<void> wipe() async {
    // Commencé tout de suite : un effacement bloqué ne le retarde pas.
    final cleared = reminders.clear();
    try {
      await inner.wipe();
    } finally {
      await cleared;
    }
  }
}

/// Prévient quand un mot de passe est donné, avant la connexion qui en résulte :
/// le verrou ne demande pas le code en plus.
class _PasswordWatch implements AuthService {
  _PasswordWatch(this.inner, this.onPassword);

  final AuthService inner;
  final void Function({required bool given}) onPassword;

  Future<AuthUser> _watch(Future<AuthUser> Function() signIn) async {
    onPassword(given: true);
    try {
      return await signIn();
    } catch (_) {
      onPassword(given: false);
      rethrow;
    }
  }

  @override
  Future<AuthUser> signInWithEmail(String email, String password) =>
      _watch(() => inner.signInWithEmail(email, password));

  @override
  Future<AuthUser> createAccountWithEmail(String email, String password) =>
      _watch(() => inner.createAccountWithEmail(email, password));

  @override
  Stream<AuthUser?> authStateChanges() => inner.authStateChanges();
  @override
  Future<void> sendPasswordReset(String email) =>
      inner.sendPasswordReset(email);
  @override
  Future<void> reauthenticate(String password) =>
      inner.reauthenticate(password);
  @override
  Future<void> deleteCurrentUser({String? uid}) =>
      inner.deleteCurrentUser(uid: uid);
  @override
  Future<void> signOut() => inner.signOut();
}

/// Parcours complet : connexion (ou adhésion / première installation), puis
/// espace de la radio, garde de session et coquille selon les droits.
class AppRoot extends StatefulWidget {
  const AppRoot({required this.services, this.isWeb = kIsWeb, super.key});

  final AppServices services;

  /// Dans un navigateur, un effacement manqué vient surtout d'un autre onglet.
  final bool isWeb;

  @override
  State<AppRoot> createState() => _AppRootState();
}

class _AppRootState extends State<AppRoot> {
  /// Vrai tant qu'une page d'adhésion ou d'installation est ouverte : la
  /// connexion émise par la création du compte ne doit rien résoudre avant
  /// la fin de son parcours (la page reste montée, au-dessus, dans le
  /// Navigator).
  bool _flowOpen = false;

  /// Après effacement du cache local (révocation ou déconnexion volontaire),
  /// la base locale est arrêtée jusqu'au redémarrage : on n'affiche plus
  /// qu'un avis neutre, sans aucun accès aux données, et l'écran de
  /// connexion reste inaccessible.
  String? _endMessage;

  /// Documents restés sur l'appareil au nom de la personne dont l'accès est
  /// retiré. Seul leur nombre est dit : elle ne voit plus rien de la radio.
  int _leftDocuments = 0;

  /// Vrai si l'effacement en cours vient de « Se déconnecter », ou suit la
  /// suppression du compte.
  bool _voluntary = false;

  /// Suppression du compte ouverte, à la place de l'accueil.
  ({AuthUser user, String workspaceId})? _deletion;

  /// Vrai pendant que la suppression a lieu : sa page reste jusqu'au bout.
  bool _deletionBusy = false;

  /// Personne dont le compte n'existe plus : l'effacement manqué se redemande
  /// ici, car elle ne peut pas se reconnecter pour le refaire.
  String? _deletedUid;

  /// Vrai une fois les données de l'appareil effacées.
  bool _erased = false;

  /// Vrai une fois effacées aussi, après la suppression du compte, les saisies
  /// que l'appareil gardait pour cette personne.
  bool _entriesErased = false;

  /// Vrai si la dernière déconnexion demandée a échoué : à refaire.
  bool _signOutFailed = false;

  /// « Code oublié », mais l'appareil a refusé d'effacer le code.
  bool _codeKept = false;

  /// Espace de la radio, une fois trouvé.
  String? _workspaceId;

  LockLayerState? _lockLayer;
  StreamSubscription<AuthUser?>? _userSub;

  /// Pour les pages où un mot de passe est donné.
  late final AuthService _passwordAuth = _PasswordWatch(
    widget.services.auth,
    ({required given}) => _lockLayer?.enteringPassword = given,
  );

  @override
  void initState() {
    super.initState();
    _lockLayer = LockLayer.maybeOf(context)
      ?..onForgotten = _leaveForgotten
      ..onUserGone = _onUserGone;
    // Session fermée ailleurs, ou autre personne : les rappels de la précédente
    // ne restent pas.
    _userSub = widget.services.auth.authStateChanges().listen((user) {
      unawaited(widget.services.reminders.keepOnlyFor(user?.uid));
      if (mounted &&
          !_deletionBusy &&
          _deletion != null &&
          _deletion!.user.uid != user?.uid) {
        setState(() => _deletion = null);
      }
    }, onError: (Object _) {});
  }

  @override
  void dispose() {
    unawaited(_userSub?.cancel());
    _lockLayer
      ?..onForgotten = null
      ..onUserGone = null;
    super.dispose();
  }

  late final LocalWipe _wipe = _NotifyingWipe(
    _WipeWithReminders(widget.services.wipe, widget.services.reminders),
    ({required erased}) {
      // La file des saisies reste : elle est le seul indice d'une saisie perdue,
      // et chacun n'y voit que les siennes. Seule la suppression du compte
      // l'efface ([_finishDeletion]).
      _erased = _erased || erased;
      if (mounted) {
        setState(
          () => _endMessage = _voluntary
              // Pas encore fini : [_leave] ou [_finishDeletion] dira la suite.
              ? (_deletedUid != null ? _msgDeleting : _msgSigningOut)
              : (erased
                    ? _msgRevoked
                    : _msgRevokedNotWiped(isWeb: widget.isWeb)),
        );
      }
    },
  );

  /// L'effacement de la garde de session : [uid] n'a plus accès à
  /// [workspaceId].
  LocalWipe _revokedWipe(String uid, String workspaceId) =>
      _NotifyingWipe(_wipe, ({required erased}) {
        if (!mounted || _voluntary) return;
        setState(
          () => _leftDocuments = widget.services.cash.documents.outbox
              .keptCount(uid, workspaceId: workspaceId),
        );
      });

  Future<bool>? _leaving;

  /// Déconnexion volontaire : efface les données locales, puis déconnecte. Vrai
  /// si la déconnexion a eu lieu ; sinon, on peut la redemander.
  Future<bool> _signOut() async {
    final done = await (_leaving ??= _leave());
    if (!done) _leaving = null;
    return done;
  }

  Future<bool> _leave() async {
    _voluntary = true;
    // L'accueil part aussitôt : plus aucun bouton, et rien n'y relit de données
    // ni n'y programme de rappel pendant l'effacement.
    setState(() {
      _signOutFailed = false;
      _endMessage = _msgSigningOut;
    });
    if (!_erased) {
      try {
        await _wipe.wipe();
      } catch (_) {
        // Un autre onglet ouvert, le plus souvent. La déconnexion a lieu quand
        // même, et [_wipe] l'a dit à l'écran.
      }
    }
    var done = false;
    try {
      await widget.services.auth.signOut();
      done = true;
    } catch (_) {
      // Dit à l'écran, avec de quoi recommencer.
    }
    if (mounted) {
      setState(() {
        _signOutFailed = !done;
        _endMessage = done
            ? (_erased ? _msgSignedOut : _msgNotWiped(isWeb: widget.isWeb))
            : (_erased ? _msgNotSignedOut : _msgNotWipedNorSignedOut);
      });
    }
    return done;
  }

  /// Supprimer le compte de [user]. Les pages ouvertes et l'accueil se ferment :
  /// plus aucune saisie ne peut partir entre la question et la suppression.
  void _openDeletion(AuthUser user, String workspaceId) {
    _dropPagesAbove();
    setState(() => _deletion = (user: user, workspaceId: workspaceId));
  }

  void _closeDeletion() => setState(() => _deletion = null);

  /// Le compte de [uid] n'existe plus : efface l'appareil, puis ses saisies en
  /// file et son code. Se redemande si l'effacement a échoué.
  Future<void> _finishDeletion(String uid) async {
    if (!mounted || _endMessage == _msgDeleting) return;
    _voluntary = true;
    _deletedUid = uid;
    setState(() {
      _deletion = null;
      _endMessage = _msgDeleting;
    });
    if (!_erased) {
      try {
        await _wipe.wipe();
      } catch (_) {
        // Dit à l'écran, avec de quoi recommencer.
      }
    }
    try {
      _entriesErased = await widget.services.cash
          .eraseEntriesOf(uid)
          .timeout(_wipeTimeout);
    } catch (_) {
      _entriesErased = false;
    }
    try {
      await widget.services.crashes?.erase();
    } catch (_) {
      // Aucune donnée de la radio, ni de la personne : rien à redemander.
    }
    try {
      await widget.services.lock.forget(uid);
    } on LockException {
      // Il ne sera plus demandé : personne ne se connecte avec ce compte.
    }
    if (mounted) {
      setState(
        () => _endMessage = _erased && _entriesErased
            ? _msgDeleted
            : _msgDeletedNotWiped(isWeb: widget.isWeb),
      );
    }
  }

  /// « Code oublié », depuis le verrou : la même question, la même déconnexion,
  /// et le code n'est retiré qu'une fois [uid] déconnecté.
  Future<void> _leaveForgotten(BuildContext lockContext, String uid) async {
    final s = widget.services;
    final leave = await confirmSignOut(
      lockContext,
      cash: s.cash,
      waitForPendingWrites: s.waitForPendingWrites,
      uid: uid,
      workspaceId: _workspaceId,
    );
    if (!leave || !mounted) return;
    _dropPagesAbove();
    if (!await _signOut()) {
      throw const LockException("La déconnexion n'a pas abouti. Réessayez.");
    }
    try {
      await s.lock.forget(uid);
    } on LockException {
      if (mounted) setState(() => _codeKept = true);
    }
  }

  void _onUserGone() {
    // Une adhésion manquée supprime le compte qu'elle vient de créer : sa page
    // reste, pour en dire le motif.
    if (mounted && !_flowOpen) _dropPagesAbove();
  }

  /// Retire d'un coup, sans animation, ce qui est ouvert au-dessus de l'accueil :
  /// le verrou se lève à la déconnexion et ne doit rien en laisser voir.
  void _dropPagesAbove() {
    final navigator = Navigator.of(context);
    while (true) {
      late Route<void> top;
      navigator.popUntil((route) {
        top = route;
        return true;
      });
      if (top.isFirst) return;
      navigator.removeRoute(top);
    }
  }

  /// Adhésion par code du compte déjà connecté, sans fiche de membre.
  void _openClaim(AuthUser user, String workspaceId) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (routeContext) => Scaffold(
          appBar: AppBar(title: const Text("Rejoindre l'équipe")),
          body: SafeArea(
            child: ClaimInvitePage(
              user: user,
              repo: widget.services.workspaces,
              workspaceId: workspaceId,
              onDone: () => Navigator.of(routeContext).pop(),
              onDeleteAccount: () => _openDeletion(user, workspaceId),
            ),
          ),
        ),
      ),
    );
  }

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
      auth: _passwordAuth,
      repo: widget.services.workspaces,
      onDone: onDone,
    ),
  );

  void _openSetup() => _openFlow(
    'Première installation',
    (onDone) => SetupPage(
      auth: _passwordAuth,
      repo: widget.services.workspaces,
      onDone: onDone,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final end = _endMessage;
    if (end != null) {
      return Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const BrandLogo(size: 72),
                const SizedBox(height: 16),
                if (end == _msgSigningOut || end == _msgDeleting) ...[
                  const CircularProgressIndicator(),
                  const SizedBox(height: 16),
                ],
                Semantics(
                  liveRegion: true,
                  child: Text(end, textAlign: TextAlign.center),
                ),
                if (_signOutFailed) ...[
                  const SizedBox(height: 16),
                  FilledButton(
                    style: const ButtonStyle(
                      minimumSize: WidgetStatePropertyAll(Size(64, 48)),
                    ),
                    onPressed: () => unawaited(_signOut()),
                    child: const Text('Réessayer'),
                  ),
                ],
                if (_deletedUid case final uid?
                    when !(_erased && _entriesErased) &&
                        end != _msgDeleting) ...[
                  const SizedBox(height: 16),
                  FilledButton(
                    key: const Key('deleted-wipe-again'),
                    style: const ButtonStyle(
                      minimumSize: WidgetStatePropertyAll(Size(64, 48)),
                    ),
                    onPressed: () => unawaited(_finishDeletion(uid)),
                    child: const Text('Réessayer'),
                  ),
                ],
                if (_codeKept) ...[
                  const SizedBox(height: 16),
                  const Text(_msgCodeKept, textAlign: TextAlign.center),
                ],
                if (_leftDocuments > 0) ...[
                  const SizedBox(height: 16),
                  Text(
                    _leftDocuments == 1
                        ? '1 document reste sur cet appareil (refusé, en '
                              'attente ou illisible). Vous le retrouverez si '
                              'votre accès est rendu.'
                        : '$_leftDocuments documents restent sur cet appareil '
                              '(refusés, en attente ou illisibles). Vous les '
                              'retrouverez si votre accès est rendu.',
                    key: const Key('revoked-documents'),
                    textAlign: TextAlign.center,
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    }
    final s = widget.services;
    if (_deletion case (:final user, :final workspaceId)) {
      return DeleteAccountPage(
        user: user,
        workspaceId: workspaceId,
        auth: s.auth,
        team: s.team,
        link: s.link,
        confirmUnsent: (context) => confirmSignOut(
          context,
          cash: s.cash,
          waitForPendingWrites: s.waitForPendingWrites,
          uid: user.uid,
          workspaceId: workspaceId,
          deleting: true,
        ),
        onBusy: (busy) => _deletionBusy = busy,
        onDeleted: () => unawaited(_finishDeletion(user.uid)),
        onClose: _closeDeletion,
      );
    }
    return AuthGate(
      auth: s.auth,
      signedOut: Scaffold(
        body: SafeArea(
          child: SignInPage(
            auth: _passwordAuth,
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
              revokedWipe: _revokedWipe,
              onWorkspace: (id) => _workspaceId = id,
              onSignOut: () => unawaited(_signOut()),
              onClaim: _openClaim,
              onDeleteAccount: _openDeletion,
            ),
    );
  }
}

/// Utilisateur connecté : trouve l'espace de la radio puis garde la session.
class _SignedIn extends StatefulWidget {
  const _SignedIn({
    required this.user,
    required this.services,
    required this.revokedWipe,
    required this.onWorkspace,
    required this.onSignOut,
    required this.onClaim,
    required this.onDeleteAccount,
    super.key,
  });

  final AuthUser user;
  final AppServices services;
  final LocalWipe Function(String uid, String workspaceId) revokedWipe;
  final void Function(String? id) onWorkspace;
  final VoidCallback onSignOut;
  final void Function(AuthUser user, String workspaceId) onClaim;
  final void Function(AuthUser user, String workspaceId) onDeleteAccount;

  @override
  State<_SignedIn> createState() => _SignedInState();
}

class _SignedInState extends State<_SignedIn> {
  late Future<String?> _workspaceId = _find();

  Future<String?> _find() async {
    final id = await widget.services.workspaces.currentWorkspaceId();
    if (mounted) widget.onWorkspace(id);
    return id;
  }

  bool _signingOut = false;

  /// Déconnexion sans accueil : même question et même effacement.
  Future<void> _signOut({String? workspaceId}) async {
    if (_signingOut) return;
    _signingOut = true;
    try {
      final leave = await confirmSignOut(
        context,
        cash: widget.services.cash,
        waitForPendingWrites: widget.services.waitForPendingWrites,
        uid: widget.user.uid,
        workspaceId: workspaceId,
      );
      if (leave && mounted) widget.onSignOut();
    } finally {
      _signingOut = false;
    }
  }

  Widget _message(String text, {VoidCallback? retry}) => Scaffold(
    body: Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const BrandLogo(size: 72),
            const SizedBox(height: 16),
            Text(text, textAlign: TextAlign.center),
            const SizedBox(height: 16),
            if (retry != null) ...[
              FilledButton(onPressed: retry, child: const Text('Réessayer')),
              const SizedBox(height: 8),
            ],
            OutlinedButton(
              onPressed: () => unawaited(_signOut()),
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
          return const Scaffold(body: BrandedWait());
        }
        if (snap.hasError) {
          return _message(
            _msgUnreachable,
            retry: () => setState(() => _workspaceId = _find()),
          );
        }
        final ws = snap.data;
        if (ws == null) return _message(msgNotConfigured);
        // Scaffold : fond et styles pour les états d'attente de la garde.
        return Scaffold(
          body: SessionGuard(
            session: s.session,
            auth: s.auth,
            wipe: widget.revokedWipe(widget.user.uid, ws),
            workspaceId: ws,
            user: widget.user,
            onSignOut: () => unawaited(_signOut(workspaceId: ws)),
            onClaimInvite: () => widget.onClaim(widget.user, ws),
            onDeleteAccount: () => widget.onDeleteAccount(widget.user, ws),
            onNoMember: () => unawaited(s.reminders.clear()),
            child: (me) => HomeShell(
              me: me,
              workspaceId: ws,
              onSignOut: widget.onSignOut,
              onDeleteAccount: () => widget.onDeleteAccount(widget.user, ws),
              organizations: s.organizations,
              team: s.team,
              cash: s.cash,
              lock: s.lock,
              biometrics: s.biometrics,
              reminders: s.reminders,
              updates: s.updates,
              crashes: s.crashes,
              crashReports: s.crashReports,
              workspaces: s.workspaces,
              link: s.link,
              pendingWrites: s.pendingWrites,
              waitForPendingWrites: s.waitForPendingWrites,
              pickImage: s.pickImage,
              pickDate: s.pickDate,
            ),
          ),
        );
      },
    );
  }
}
