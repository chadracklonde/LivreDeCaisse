import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:material_ui/material_ui.dart';

import '../data/auth_service.dart';
import '../data/workspace_repository.dart';

const _msgInviteInvalid = "Code d'invitation invalide ou déjà utilisé.";
const _msgInviteOtherEmail =
    'Cette invitation est réservée à une autre adresse e-mail.';
const _msgNotConfigured = "Cette installation n'est pas encore configurée.";
const _msgFieldsRequired = 'Renseignez tous les champs.';
const _msgGeneric = 'Une erreur est survenue. Réessayez.';
const _msgKeepAccount =
    'Une erreur est survenue. Vérifiez votre connexion, puis connectez-vous avec cet e-mail pour continuer.';

/// Adhésion par code d'invitation : crée le compte, puis réclame l'invitation.
/// Si l'invitation est refusée, le compte qui vient d'être créé est supprimé
/// (aucun compte orphelin).
class JoinPage extends StatefulWidget {
  const JoinPage({
    required this.auth,
    required this.repo,
    this.onDone,
    super.key,
  });

  final AuthService auth;
  final WorkspaceRepository repo;
  final VoidCallback? onDone;

  @override
  State<JoinPage> createState() => _JoinPageState();
}

class _JoinPageState extends State<JoinPage> {
  final _name = TextEditingController();
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _code = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _email.dispose();
    _password.dispose();
    _code.dispose();
    super.dispose();
  }

  /// Supprime le compte qui vient d'être créé. Si la suppression échoue,
  /// déconnecte au mieux pour ne pas laisser une session sans adhésion.
  Future<void> _rollback(String message) async {
    try {
      await widget.auth.deleteCurrentUser();
    } catch (_) {
      try {
        await widget.auth.signOut();
      } catch (_) {
        // Rien de plus à tenter ; le message de la cause reste affiché.
      }
    }
    if (mounted) setState(() => _error = message);
  }

  Future<void> _submit() async {
    if (_busy) return;
    final name = _name.text.trim();
    final email = _email.text.trim();
    final code = _code.text.trim().toUpperCase();
    if (name.isEmpty ||
        email.isEmpty ||
        _password.text.isEmpty ||
        code.isEmpty) {
      setState(() => _error = _msgFieldsRequired);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final AuthUser user;
      try {
        user = await widget.auth.createAccountWithEmail(email, _password.text);
      } on AuthFailure catch (e) {
        if (mounted) setState(() => _error = e.messageFr);
        return;
      }
      // Lecture : aucune écriture n'a eu lieu, la suppression est sans risque.
      final String? workspaceId;
      try {
        workspaceId = await widget.repo.currentWorkspaceId();
      } on FirebaseException {
        await _rollback(_msgGeneric);
        return;
      }
      if (workspaceId == null) {
        await _rollback(_msgNotConfigured);
        return;
      }
      try {
        await widget.repo.claimInvite(
          workspaceId: workspaceId,
          user: user,
          code: code,
          displayName: name,
        );
      } on InviteInvalid catch (e) {
        await _rollback(
          e.problem == InviteProblem.wrongEmail
              ? _msgInviteOtherEmail
              : _msgInviteInvalid,
        );
        return;
      } on FirebaseException catch (e) {
        if (e.code == 'permission-denied') {
          await _rollback(_msgInviteInvalid);
        } else if (mounted) {
          // Issue inconnue : l'écriture a pu aboutir, on garde le compte.
          setState(() => _error = _msgKeepAccount);
        }
        return;
      }
      if (mounted) widget.onDone?.call();
    } catch (_) {
      if (mounted) setState(() => _error = _msgKeepAccount);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 400),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                "Rejoindre l'équipe",
                style: Theme.of(context).textTheme.headlineSmall,
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _name,
                decoration: const InputDecoration(labelText: 'Votre nom'),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _email,
                keyboardType: TextInputType.emailAddress,
                autofillHints: const [AutofillHints.email],
                decoration: const InputDecoration(labelText: 'Adresse e-mail'),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _password,
                obscureText: true,
                autofillHints: const [AutofillHints.newPassword],
                decoration: const InputDecoration(labelText: 'Mot de passe'),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _code,
                textCapitalization: TextCapitalization.characters,
                decoration: const InputDecoration(
                  labelText: "Code d'invitation",
                ),
                onSubmitted: (_) => _submit(),
              ),
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ],
              const SizedBox(height: 16),
              FilledButton(
                onPressed: _busy ? null : _submit,
                child: const Text('Rejoindre'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
