import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:material_ui/material_ui.dart';

import '../data/auth_service.dart';
import '../data/workspace_repository.dart';
import 'account_flow.dart';
import 'brand_logo.dart';

/// Adhésion par code pour une personne DÉJÀ connectée mais sans fiche de
/// membre (par exemple après un parcours d'adhésion interrompu) : aucun
/// compte n'est créé, seule l'invitation est réclamée.
class ClaimInvitePage extends StatefulWidget {
  const ClaimInvitePage({
    required this.user,
    required this.repo,
    required this.workspaceId,
    this.onDone,
    this.onDeleteAccount,
    super.key,
  });

  final AuthUser user;
  final WorkspaceRepository repo;
  final String workspaceId;
  final VoidCallback? onDone;

  /// Pour qui a quitté l'équipe sans que son compte soit supprimé, ou n'a plus
  /// d'invitation à attendre.
  final VoidCallback? onDeleteAccount;

  @override
  State<ClaimInvitePage> createState() => _ClaimInvitePageState();
}

class _ClaimInvitePageState extends State<ClaimInvitePage> {
  final _name = TextEditingController();
  final _code = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _code.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    final name = _name.text.trim();
    final code = _code.text.trim().toUpperCase();
    if (name.isEmpty || code.isEmpty) {
      setState(() => _error = msgFieldsRequired);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    String? error;
    try {
      await widget.repo.claimInvite(
        workspaceId: widget.workspaceId,
        user: widget.user,
        code: code,
        displayName: name,
      );
    } on InviteInvalid catch (e) {
      error = e.problem == InviteProblem.wrongEmail
          ? msgInviteOtherEmail
          : msgInviteInvalid;
    } on FirebaseException catch (e) {
      error = e.code == 'permission-denied' ? msgInviteInvalid : msgGeneric;
    } catch (_) {
      error = msgGeneric;
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = error;
    });
    if (error == null) widget.onDone?.call();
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
              const Center(child: BrandLogo(size: 64)),
              const SizedBox(height: 12),
              Text('Connecté en tant que ${widget.user.email}.'),
              const SizedBox(height: 16),
              TextField(
                controller: _name,
                decoration: const InputDecoration(labelText: 'Votre nom'),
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
              if (widget.onDeleteAccount case final onDelete?) ...[
                const SizedBox(height: 24),
                TextButton(
                  key: const Key('claim-delete-account'),
                  style: const ButtonStyle(
                    minimumSize: WidgetStatePropertyAll(Size(64, 48)),
                  ),
                  onPressed: _busy ? null : onDelete,
                  child: const Text('Supprimer mon compte'),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
