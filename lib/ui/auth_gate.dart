import 'package:material_ui/material_ui.dart';

import '../data/auth_service.dart';

/// Montre `signedIn` seulement quand un utilisateur est connecté ;
/// sinon `signedOut`. Avant le premier état, un indicateur neutre.
class AuthGate extends StatelessWidget {
  const AuthGate({
    required this.auth,
    required this.signedIn,
    required this.signedOut,
    super.key,
  });

  final AuthService auth;
  final Widget Function(AuthUser) signedIn;
  final Widget signedOut;

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<AuthUser?>(
      stream: auth.authStateChanges(),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting &&
            !snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }
        final user = snapshot.data;
        return user == null ? signedOut : signedIn(user);
      },
    );
  }
}
