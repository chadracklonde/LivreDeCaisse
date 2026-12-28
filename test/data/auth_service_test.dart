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

/// Utilisateur factice qui note les suppressions demandées.
// ignore: must_be_immutable
class _RecordingUser extends MockUser {
  _RecordingUser({super.email});

  int deleteCalls = 0;

  @override
  Future<void> delete() async {
    deleteCalls++;
  }
}

/// Note les adresses à qui un lien de réinitialisation est envoyé.
class _RecordingAuth extends MockFirebaseAuth {
  final resets = <String>[];

  @override
  Future<void> sendPasswordResetEmail({
    required String email,
    ActionCodeSettings? actionCodeSettings,
  }) async => resets.add(email);
}

/// Utilisateur dont le test dicte la vérification du mot de passe.
// ignore: must_be_immutable
class _CheckedUser extends _RecordingUser {
  _CheckedUser({super.email});

  FirebaseAuthException? refusal;
  final checked = <AuthCredential>[];

  @override
  Future<UserCredential> reauthenticateWithCredential(
    AuthCredential? credential,
  ) async {
    checked.add(credential!);
    if (refusal case final e?) throw e;
    return _Credential();
  }
}

class _Credential extends Fake implements UserCredential {}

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

    test('adresse invalide', () {
      expect(
        fromFirebaseCode('invalid-email').messageFr,
        'Adresse e-mail invalide.',
      );
    });

    test('trop de tentatives', () {
      expect(
        fromFirebaseCode('too-many-requests').messageFr,
        'Trop de tentatives. Réessayez dans quelques minutes.',
      );
    });

    test('compte désactivé', () {
      expect(
        fromFirebaseCode('user-disabled').messageFr,
        'Ce compte est désactivé.',
      );
    });

    test('mot de passe trop faible', () {
      expect(
        fromFirebaseCode('weak-password').messageFr,
        'Mot de passe trop faible : au moins 8 caractères, mêlant lettres et chiffres.',
      );
    });

    test('le code est conservé (adresse déjà utilisée reconnaissable)', () {
      final f = fromFirebaseCode('email-already-in-use');
      expect(f.code, 'email-already-in-use');
      expect(f.emailAlreadyInUse, isTrue);
      expect(fromFirebaseCode('invalid-credential').emailAlreadyInUse, isFalse);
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

    test('deleteCurrentUser supprime l\'utilisateur connecté', () async {
      final user = _RecordingUser(email: 'a@b.cd');
      final service = FirebaseAuthService(
        auth: MockFirebaseAuth(mockUser: user),
      );
      await service.signInWithEmail('a@b.cd', 'motdepasse1');
      await service.deleteCurrentUser();
      expect(user.deleteCalls, 1);
    });

    test(
      'deleteCurrentUser sans utilisateur : aucun appel, aucune erreur',
      () async {
        final user = _RecordingUser(email: 'a@b.cd');
        final service = FirebaseAuthService(
          auth: MockFirebaseAuth(mockUser: user),
        );
        await service.deleteCurrentUser();
        expect(user.deleteCalls, 0);
      },
    );

    test('reauthenticate : le mot de passe de la personne connectée', () async {
      final user = _CheckedUser(email: 'a@b.cd');
      final service = FirebaseAuthService(
        auth: MockFirebaseAuth(mockUser: user, signedIn: true),
      );
      await service.reauthenticate('motdepasse1');
      final credential = user.checked.single as EmailAuthCredential;
      expect(
        (credential.email, credential.password),
        ('a@b.cd', 'motdepasse1'),
      );
      user.refusal = FirebaseAuthException(code: 'wrong-password');
      await expectLater(
        service.reauthenticate('x'),
        throwsA(
          isA<AuthFailure>().having((e) => e.wrongCredentials, 'faux', isTrue),
        ),
      );
      expect(user.deleteCalls, 0);
    });

    test('sans session : mot de passe et suppression refusés', () async {
      final service = FirebaseAuthService(auth: MockFirebaseAuth());
      final lost = throwsA(
        isA<AuthFailure>().having((e) => e.sessionLost, 'session', isTrue),
      );
      await expectLater(service.reauthenticate('motdepasse1'), lost);
      await expectLater(service.deleteCurrentUser(uid: 'u1'), lost);
    });

    test("deleteCurrentUser : jamais le compte d'une autre personne", () async {
      final user = _RecordingUser(email: 'a@b.cd');
      final service = FirebaseAuthService(
        auth: MockFirebaseAuth(mockUser: user, signedIn: true),
      );
      await expectLater(
        service.deleteCurrentUser(uid: 'autre'),
        throwsA(isA<AuthFailure>()),
      );
      expect(user.deleteCalls, 0);
      await service.deleteCurrentUser(uid: user.uid);
      expect(user.deleteCalls, 1);
    });

    test(
      'sendPasswordReset : une demande, à l\'adresse sans espaces',
      () async {
        final auth = _RecordingAuth();
        await FirebaseAuthService(auth: auth).sendPasswordReset(' a@b.cd ');
        expect(auth.resets, ['a@b.cd']);
      },
    );
  });
}
