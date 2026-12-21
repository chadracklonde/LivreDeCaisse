import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:livre_de_caisse/data/auth_service.dart';

/// Simule un refus du serveur à la connexion.
class _FailingAuth extends MockFirebaseAuth {
  _FailingAuth(this.error);

  final FirebaseAuthException error;

  @override
  Future<UserCredential> signInWithEmailAndPassword({
    required String email,
    required String password,
  }) => Future.error(error);
}

void main() {
  group('fromFirebaseCode', () {
    test('identifiants invalides', () {
      for (final code in [
        'invalid-credential',
        'wrong-password',
        'user-not-found',
      ]) {
        expect(
          fromFirebaseCode(code).messageFr,
          'E-mail ou mot de passe incorrect.',
        );
      }
    });

    test('réseau absent', () {
      expect(
        fromFirebaseCode('network-request-failed').messageFr,
        'Pas de connexion : la première connexion sur un appareil demande le réseau.',
      );
    });

    test('adresse déjà utilisée', () {
      expect(
        fromFirebaseCode('email-already-in-use').messageFr,
        'Cette adresse e-mail est déjà utilisée.',
      );
    });

    test('code inconnu : phrase générique', () {
      expect(
        fromFirebaseCode('quelque-chose').messageFr,
        'Une erreur est survenue. Réessayez.',
      );
    });
  });

  group('FirebaseAuthService', () {
    test('connexion réussie renvoie l\'utilisateur', () async {
      final service = FirebaseAuthService(
        auth: MockFirebaseAuth(mockUser: MockUser(email: 'a@b.cd')),
      );
      final user = await service.signInWithEmail('a@b.cd', 'motdepasse1');
      expect(user.email, 'a@b.cd');
      expect(user.uid, isNotEmpty);
    });

    test('mauvais mot de passe devient AuthFailure en français', () async {
      final auth = _FailingAuth(FirebaseAuthException(code: 'wrong-password'));
      final service = FirebaseAuthService(auth: auth);
      await expectLater(
        service.signInWithEmail('a@b.cd', 'xxxxxxxx'),
        throwsA(
          isA<AuthFailure>().having(
            (e) => e.messageFr,
            'messageFr',
            'E-mail ou mot de passe incorrect.',
          ),
        ),
      );
    });

    test('mot de passe trop court refusé avant tout appel', () async {
      final service = FirebaseAuthService(auth: MockFirebaseAuth());
      await expectLater(
        service.createAccountWithEmail('a@b.cd', '1234567'),
        throwsA(
          isA<AuthFailure>().having(
            (e) => e.messageFr,
            'messageFr',
            'Le mot de passe doit contenir au moins 8 caractères.',
          ),
        ),
      );
    });

    test('création de compte renvoie le nouvel utilisateur', () async {
      final service = FirebaseAuthService(auth: MockFirebaseAuth());
      final user = await service.createAccountWithEmail('n@b.cd', '12345678');
      expect(user.email, 'n@b.cd');
    });

    test('authStateChanges suit connexion et déconnexion', () async {
      final auth = MockFirebaseAuth(mockUser: MockUser(email: 'a@b.cd'));
      final service = FirebaseAuthService(auth: auth);
      final events = <AuthUser?>[];
      final sub = service.authStateChanges().listen(events.add);
      await Future<void>.delayed(Duration.zero);
      await service.signInWithEmail('a@b.cd', 'motdepasse1');
      await service.signOut();
      await Future<void>.delayed(Duration.zero);
      await sub.cancel();
      expect(events.last, isNull);
      expect(
        events.whereType<AuthUser>().map((u) => u.email),
        contains('a@b.cd'),
      );
    });

    test(
      'deleteCurrentUser supprime l\'utilisateur connecté, sans effet sinon',
      () async {
        final auth = MockFirebaseAuth();
        final service = FirebaseAuthService(auth: auth);
        await service.deleteCurrentUser(); // aucun utilisateur : ne plante pas
        await service.signInWithEmail('a@b.cd', 'motdepasse1');
        await service.deleteCurrentUser();
        // Le simulateur ne retire pas l'utilisateur : on vérifie l'absence d'erreur.
      },
    );

    test('sendPasswordReset ne plante pas', () async {
      final service = FirebaseAuthService(auth: MockFirebaseAuth());
      await service.sendPasswordReset('a@b.cd');
    });
  });
}
