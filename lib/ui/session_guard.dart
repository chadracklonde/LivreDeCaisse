import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../data/auth_service.dart';
import '../data/member_session.dart';
import '../domain/member.dart';
import 'brand_logo.dart';

enum _Phase { waiting, active, ending, noMember }

/// Ne montre `child` que pour un membre actif. Un membre révoqué voit son
/// cache local effacé puis est déconnecté (une seule fois).
/// Limite hors ligne : la révocation n'est vue qu'à la prochaine synchronisation.
class SessionGuard extends StatefulWidget {
  const SessionGuard({
    required this.session,
    required this.auth,
    required this.wipe,
    required this.workspaceId,
    required this.user,
    required this.child,
    required this.onSignOut,
    this.retryDelay = const Duration(seconds: 5),
    this.onClaimInvite,
    this.onDeleteAccount,
    this.onNoMember,
    super.key,
  });

  final MemberSession session;
  final AuthService auth;
  final LocalWipe wipe;
  final String workspaceId;
  final AuthUser user;
  final Widget Function(Member) child;

  /// « Se déconnecter » de l'écran « accès pas encore accordé » : c'est à
  /// l'application d'effacer d'abord les données de l'appareil.
  final VoidCallback onSignOut;

  /// Délai avant de se réabonner après une erreur de lecture.
  final Duration retryDelay;

  /// Si fourni, l'écran « accès pas encore accordé » propose de saisir un
  /// code d'invitation (adhésion du compte déjà connecté).
  final VoidCallback? onClaimInvite;

  /// Si fourni, le même écran propose de supprimer le compte : la suppression a
  /// pu s'arrêter après la fiche.
  final VoidCallback? onDeleteAccount;

  /// La personne n'a pas, ou plus, de fiche de membre.
  final VoidCallback? onNoMember;

  @override
  State<SessionGuard> createState() => _SessionGuardState();
}

class _SessionGuardState extends State<SessionGuard> {
  StreamSubscription<Member?>? _sub;
  Timer? _retry;
  _Phase _phase = _Phase.waiting;
  Member? _member;
  bool _endStarted = false;

  @override
  void initState() {
    super.initState();
    _subscribe();
  }

  @override
  void didUpdateWidget(SessionGuard old) {
    super.didUpdateWidget(old);
    if (old.session != widget.session ||
        old.workspaceId != widget.workspaceId ||
        old.user.uid != widget.user.uid) {
      _sub?.cancel();
      _retry?.cancel();
      _phase = _Phase.waiting;
      _member = null;
      _endStarted = false;
      _subscribe();
    }
  }

  void _subscribe() {
    _sub = widget.session
        .watchMember(widget.workspaceId, widget.user.uid)
        .listen(_onMember, onError: _onError);
  }

  void _onError(Object error) {
    // Erreur de lecture : on reste neutre, sans rien effacer.
    // (y compris un refus de lecture : jamais traité comme une révocation).
    if (!mounted || _phase == _Phase.ending) return;
    _sub?.cancel();
    _sub = null;
    _retry?.cancel();
    _retry = Timer(widget.retryDelay, () {
      _retry = null;
      if (mounted && _phase != _Phase.ending) _subscribe();
    });
    setState(() {
      _phase = _Phase.waiting;
      _member = null;
    });
  }

  void _onMember(Member? member) {
    if (!mounted) return;
    if (member == null) {
      if (_phase == _Phase.ending) return;
      setState(() {
        _phase = _Phase.noMember;
        _member = null;
      });
      widget.onNoMember?.call();
    } else if (member.status == MemberStatus.active) {
      if (_phase == _Phase.ending) return;
      setState(() {
        _phase = _Phase.active;
        _member = member;
      });
    } else {
      setState(() {
        _phase = _Phase.ending;
        _member = null;
      });
      if (!_endStarted) {
        _endStarted = true;
        _endSession();
      }
    }
  }

  Future<void> _endSession() async {
    final wipe = widget.wipe;
    final auth = widget.auth;
    try {
      await wipe.wipe();
    } catch (_) {
      // L'échec de l'effacement ne doit pas empêcher la déconnexion ; c'est
      // l'application qui le dit.
    }
    try {
      await auth.signOut();
    } catch (_) {}
  }

  @override
  void dispose() {
    _sub?.cancel();
    _retry?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    switch (_phase) {
      case _Phase.waiting:
        return const BrandedWait();
      case _Phase.active:
        return widget.child(_member!);
      case _Phase.ending:
        return const BrandedWait(message: 'Fin de session…');
      case _Phase.noMember:
        return Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const BrandLogo(size: 72),
                const SizedBox(height: 16),
                const Text('Votre accès n\'a pas encore été accordé.'),
                const SizedBox(height: 16),
                if (widget.onClaimInvite != null) ...[
                  FilledButton(
                    onPressed: widget.onClaimInvite,
                    child: const Text("J'ai un code d'invitation"),
                  ),
                  const SizedBox(height: 8),
                ],
                FilledButton(
                  onPressed: widget.onSignOut,
                  child: const Text('Se déconnecter'),
                ),
                if (widget.onDeleteAccount case final onDelete?) ...[
                  const SizedBox(height: 8),
                  TextButton(
                    key: const Key('no-member-delete-account'),
                    style: const ButtonStyle(
                      minimumSize: WidgetStatePropertyAll(Size(64, 48)),
                    ),
                    onPressed: onDelete,
                    child: const Text('Supprimer mon compte'),
                  ),
                ],
              ],
            ),
          ),
        );
    }
  }
}
