import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart' show FirebaseException;
import 'package:material_ui/material_ui.dart';

import '../data/auth_service.dart';
import '../data/team_repository.dart';
import '../domain/link_state.dart';
import '../domain/privacy_text.dart' show privacyContact;

const _minButton = ButtonStyle(
  minimumSize: WidgetStatePropertyAll(Size(64, 48)),
);

/// Mot à saisir pour confirmer.
const deleteAccountWord = 'SUPPRIMER';

const msgDirectorStays =
    "Vous êtes le Directeur : sans vous, l'espace n'aurait plus de "
    'responsable. Écrivez à $privacyContact.';
const _msgOffline = 'La suppression du compte demande une connexion.';
const _msgNameStays =
    'Votre nom reste sur les opérations que vous avez saisies : ce sont les '
    'comptes de la radio.';
const _msgAccountLeft =
    'Votre accès est supprimé, mais pas encore votre compte. Réessayez.';
const _msgMaybeGone =
    'Si ce mot de passe est le bon, votre compte est peut-être déjà supprimé : '
    'revenez en arrière, puis déconnectez-vous.';
const _msgRefused =
    "Le serveur a refusé : rien n'est supprimé. Écrivez à $privacyContact.";
const _msgNothing = "Une erreur est survenue : rien n'est supprimé. Réessayez.";
const _msgAccessUnknown =
    "La suppression n'a pas abouti : votre accès est peut-être supprimé, votre "
    'compte ne l\'est pas. Vérifiez la connexion, puis réessayez.';

/// « Supprimer mon compte », dans les réglages. Le Directeur ([onDelete] nul) y
/// lit pourquoi il ne le peut pas.
class DeleteAccountSection extends StatelessWidget {
  const DeleteAccountSection({required this.onDelete, super.key});

  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Semantics(
        header: true,
        child: Text(
          'Supprimer mon compte',
          style: Theme.of(context).textTheme.titleMedium,
        ),
      ),
      const SizedBox(height: 8),
      if (onDelete == null)
        const SelectableText(msgDirectorStays)
      else ...[
        const Text("Vous n'aurez plus accès à l'application."),
        const SizedBox(height: 12),
        OutlinedButton(
          key: const Key('settings-delete-account'),
          style: _minButton,
          onPressed: onDelete,
          child: const Text('Supprimer mon compte'),
        ),
      ],
    ],
  );
}

/// Suppression par la personne elle-même : mot de passe vérifié, puis sa fiche
/// de membre, puis son compte. Chaque étape se refait sans risque : après un
/// arrêt, recommencer termine.
///
/// Affichée à la place de l'accueil, et non par-dessus : sa fiche supprimée,
/// l'accueil se ferme avec tout ce qu'il a ouvert.
class DeleteAccountPage extends StatefulWidget {
  const DeleteAccountPage({
    required this.user,
    required this.workspaceId,
    required this.auth,
    required this.team,
    required this.link,
    required this.confirmUnsent,
    required this.onBusy,
    required this.onDeleted,
    required this.onClose,
    super.key,
  });

  final AuthUser user;
  final String workspaceId;
  final AuthService auth;
  final TeamRepository team;
  final Stream<LinkState> Function() link;

  /// Demande quoi faire des saisies non envoyées ; faux : rien n'est supprimé.
  final Future<bool> Function(BuildContext context) confirmUnsent;

  /// Vrai pendant la suppression.
  final void Function(bool busy) onBusy;

  /// Le compte n'existe plus : à l'application d'effacer l'appareil.
  final VoidCallback onDeleted;
  final VoidCallback onClose;

  @override
  State<DeleteAccountPage> createState() => _DeleteAccountPageState();
}

class _DeleteAccountPageState extends State<DeleteAccountPage> {
  final _password = TextEditingController();
  final _word = TextEditingController();
  String? _passwordError, _wordError, _problem;
  bool _busy = false;

  /// La suppression de la fiche a été demandée ; le serveur l'a faite, et reste
  /// le compte.
  bool _accessAsked = false, _accessGone = false;

  @override
  void dispose() {
    _password.dispose();
    _word.dispose();
    super.dispose();
  }

  Future<bool> _offline() async {
    try {
      final link = await widget.link().first.timeout(
        const Duration(seconds: 2),
      );
      return link == LinkState.offline;
    } catch (_) {
      // Inconnu : la vérification du mot de passe le dira.
      return false;
    }
  }

  Future<void> _submit() async {
    if (_busy) return;
    final password = _password.text;
    setState(() {
      _problem = null;
      _passwordError = password.isEmpty ? 'Donnez votre mot de passe.' : null;
      _wordError = _word.text.trim() == deleteAccountWord
          ? null
          : 'Tapez $deleteAccountWord, en majuscules.';
      _busy = _passwordError == null && _wordError == null;
    });
    if (!_busy) return;
    final onBusy = widget.onBusy, onDeleted = widget.onDeleted;
    onBusy(true);
    var deleted = false;
    String? problem;
    try {
      (:deleted, :problem) = await _delete(password);
    } catch (_) {
      problem = _accessGone
          ? _msgAccountLeft
          : _accessAsked
          ? _msgAccessUnknown
          : _msgNothing;
    }
    onBusy(false);
    if (deleted) return onDeleted();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _problem = problem;
    });
  }

  /// Ni supprimé ni problème : la personne y a renoncé.
  Future<({bool deleted, String? problem})> _delete(String password) async {
    ({bool deleted, String? problem}) stop(String? problem) =>
        (deleted: false, problem: problem);

    final widget = this.widget;
    final offline = _accessGone ? '$_msgAccountLeft $_msgOffline' : _msgOffline;
    if (await _offline()) return stop(offline);
    if (!mounted || !await widget.confirmUnsent(context)) return stop(null);
    try {
      await widget.auth.reauthenticate(password);
    } on AuthFailure catch (e) {
      if (e.noNetwork) return stop(offline);
      return stop(
        _accessGone && e.wrongCredentials
            ? '${e.messageFr} $_msgMaybeGone'
            : e.messageFr,
      );
    }
    // La page a pu se fermer entre-temps : session finie ailleurs.
    if (!mounted) return stop(null);
    _accessAsked = true;
    try {
      await widget.team.leave(widget.workspaceId, widget.user.uid);
    } on CannotModifyDirector {
      return stop(msgDirectorStays);
    } on FirebaseException catch (e) {
      return stop(
        e.code == 'permission-denied' ? _msgRefused : _msgAccessUnknown,
      );
    }
    _accessGone = true;
    try {
      await widget.auth.deleteCurrentUser(uid: widget.user.uid);
    } on AuthFailure catch (e) {
      return stop(
        e.sessionLost ? '$_msgAccountLeft ${e.messageFr}' : _msgAccountLeft,
      );
    }
    return (deleted: true, problem: null);
  }

  Widget _field(
    String key,
    String label,
    TextEditingController controller,
    String? error, {
    bool obscure = false,
  }) => Padding(
    padding: const EdgeInsets.only(top: 16),
    child: TextField(
      key: Key(key),
      controller: controller,
      readOnly: _busy,
      obscureText: obscure,
      enableSuggestions: false,
      autocorrect: false,
      autofillHints: obscure ? const [AutofillHints.password] : null,
      textCapitalization: obscure
          ? TextCapitalization.none
          : TextCapitalization.characters,
      decoration: InputDecoration(
        labelText: label,
        errorText: error,
        errorMaxLines: 5,
        border: const OutlineInputBorder(),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (_, _) {
        if (!_busy) widget.onClose();
      },
      child: Scaffold(
        appBar: AppBar(
          leading: BackButton(
            key: const Key('delete-account-back'),
            onPressed: _busy ? () {} : widget.onClose,
          ),
          title: const Text('Supprimer mon compte'),
        ),
        body: SafeArea(
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      'Compte : ${widget.user.email}',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      'Votre compte et votre fiche de membre seront supprimés, '
                      'et les données de la radio effacées de cet appareil. '
                      "C'est définitif : pour revenir, il faudra une nouvelle "
                      'invitation.',
                    ),
                    const SizedBox(height: 12),
                    const Text(_msgNameStays),
                    _field(
                      'delete-account-password',
                      'Votre mot de passe',
                      _password,
                      _passwordError,
                      obscure: true,
                    ),
                    _field(
                      'delete-account-word',
                      'Tapez $deleteAccountWord',
                      _word,
                      _wordError,
                    ),
                    if (_problem case final problem?)
                      Padding(
                        padding: const EdgeInsets.only(top: 16),
                        child: Semantics(
                          liveRegion: true,
                          child: Text(
                            problem,
                            key: const Key('delete-account-problem'),
                            style: TextStyle(color: scheme.error),
                          ),
                        ),
                      ),
                    const SizedBox(height: 16),
                    FilledButton(
                      key: const Key('delete-account-yes'),
                      style: _minButton.copyWith(
                        backgroundColor: _busy
                            ? null
                            : WidgetStatePropertyAll(scheme.error),
                        foregroundColor: _busy
                            ? null
                            : WidgetStatePropertyAll(scheme.onError),
                      ),
                      onPressed: _busy ? null : () => unawaited(_submit()),
                      child: _busy
                          ? const SizedBox.square(
                              dimension: 20,
                              child: CircularProgressIndicator(
                                strokeWidth: 3,
                                semanticsLabel: 'Suppression en cours',
                              ),
                            )
                          : const Text(
                              'Supprimer définitivement',
                              textAlign: TextAlign.center,
                            ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
