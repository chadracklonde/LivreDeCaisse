import 'package:material_ui/material_ui.dart';

import '../data/auth_service.dart';
import 'brand_logo.dart';
import 'privacy_page.dart';

/// Écran de connexion. Aucune création de compte libre : seuls l'invitation
/// et la première installation (si les rappels sont fournis) y mènent.
class SignInPage extends StatefulWidget {
  const SignInPage({required this.auth, this.onJoin, this.onSetup, super.key});

  final AuthService auth;
  final VoidCallback? onJoin;
  final VoidCallback? onSetup;

  @override
  State<SignInPage> createState() => _SignInPageState();
}

class _SignInPageState extends State<SignInPage> {
  final _email = TextEditingController();
  final _password = TextEditingController();
  bool _busy = false;
  String? _error;
  String? _info;

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _signIn() async {
    setState(() {
      _busy = true;
      _error = null;
      _info = null;
    });
    try {
      await widget.auth.signInWithEmail(_email.text, _password.text);
    } on AuthFailure catch (e) {
      if (mounted) setState(() => _error = e.messageFr);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _forgot() async {
    final email = _email.text.trim();
    if (email.isEmpty) {
      setState(() {
        _info = null;
        _error = "Saisissez d'abord votre adresse e-mail.";
      });
      return;
    }
    try {
      await widget.auth.sendPasswordReset(email);
      if (mounted) {
        setState(() {
          _error = null;
          _info = 'Un e-mail de réinitialisation a été envoyé à $email.';
        });
      }
    } on AuthFailure catch (e) {
      if (mounted) {
        setState(() {
          _info = null;
          _error = e.messageFr;
        });
      }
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
              const Center(child: BrandLogo(size: 96)),
              const SizedBox(height: 12),
              Text(
                'Livre de Caisse',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.headlineMedium,
              ),
              Text(
                'Radio Maniema Libertés',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 24),
              Text(
                'Se connecter',
                style: Theme.of(context).textTheme.headlineSmall,
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _email,
                keyboardType: TextInputType.emailAddress,
                autofillHints: const [AutofillHints.username],
                decoration: const InputDecoration(labelText: 'Adresse e-mail'),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _password,
                obscureText: true,
                autofillHints: const [AutofillHints.password],
                decoration: const InputDecoration(labelText: 'Mot de passe'),
                onSubmitted: (_) => _signIn(),
              ),
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ],
              if (_info != null) ...[const SizedBox(height: 12), Text(_info!)],
              const SizedBox(height: 16),
              FilledButton(
                onPressed: _busy ? null : _signIn,
                child: const Text('Se connecter'),
              ),
              TextButton(
                onPressed: _forgot,
                child: const Text('Mot de passe oublié ?'),
              ),
              if (widget.onJoin != null)
                TextButton(
                  onPressed: widget.onJoin,
                  child: const Text("J'ai un code d'invitation"),
                ),
              if (widget.onSetup != null)
                TextButton(
                  onPressed: widget.onSetup,
                  child: const Text('Première installation de la radio'),
                ),
              TextButton(
                key: const Key('sign-in-privacy'),
                style: const ButtonStyle(
                  minimumSize: WidgetStatePropertyAll(Size(64, 48)),
                ),
                onPressed: () => openPrivacyPage(context),
                child: const Text('Confidentialité'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
