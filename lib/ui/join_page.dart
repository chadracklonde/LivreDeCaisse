import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:material_ui/material_ui.dart';

import '../data/auth_service.dart';
import '../data/workspace_repository.dart';
import 'account_flow.dart';
import 'brand_logo.dart';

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

  /// Annule le parcours (voir [undoFlowAccount]) puis affiche `message`.
  Future<void> _rollback(String message, {required bool created}) async {
    await undoFlowAccount(widget.auth, created: created);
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
      setState(() => _error = msgFieldsRequired);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final AuthUser user;
      final bool created;
      try {
        (:user, :created) = await createOrResumeAccount(
          widget.auth,
          email,
          _password.text,
        );
      } on AuthFailure catch (e) {
        if (mounted) setState(() => _error = e.messageFr);
        return;
      }
      // Lecture : aucune écriture n'a eu lieu, la suppression est sans risque.
      final String? workspaceId;
      try {
        workspaceId = await widget.repo.currentWorkspaceId();
      } on FirebaseException {
        await _rollback(msgGeneric, created: created);
        return;
      }
      if (workspaceId == null) {
        await _rollback(msgNotConfigured, created: created);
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
              ? msgInviteOtherEmail
              : msgInviteInvalid,
          created: created,
        );
        return;
      } on FirebaseException catch (e) {
        if (e.code == 'permission-denied') {
          await _rollback(msgInviteInvalid, created: created);
        } else if (mounted) {
          // Issue inconnue : l'écriture a pu aboutir, on garde le compte.
          setState(() => _error = msgKeepAccount);
        }
        return;
      }
      if (mounted) widget.onDone?.call();
    } catch (_) {
      if (mounted) setState(() => _error = msgKeepAccount);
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
              const Center(child: BrandLogo(size: 72)),
              const SizedBox(height: 12),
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
