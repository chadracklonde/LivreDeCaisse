import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';

/// Utilisateur connecté, réduit à ce dont l'application a besoin.
class AuthUser {
  const AuthUser({required this.uid, required this.email});

  final String uid;
  final String email;
}

/// Échec de connexion, avec un message déjà prêt pour l'écran.
class AuthFailure implements Exception {
  const AuthFailure(this.messageFr);

  final String messageFr;

  @override
  String toString() => messageFr;
}

const _msgPasswordTooShort =
    'Le mot de passe doit contenir au moins 8 caractères.';

/// Traduit un code d'erreur du service d'authentification en message français.
AuthFailure fromFirebaseCode(String code) {
  switch (code) {
    case 'invalid-credential':
    case 'wrong-password':
    case 'user-not-found':
      return const AuthFailure('E-mail ou mot de passe incorrect.');
    case 'network-request-failed':
      return const AuthFailure(
        'Pas de connexion : la première connexion sur un appareil demande le réseau.',
      );
    case 'email-already-in-use':
      return const AuthFailure('Cette adresse e-mail est déjà utilisée.');
    default:
      return const AuthFailure('Une erreur est survenue. Réessayez.');
  }
}

abstract class AuthService {
  Stream<AuthUser?> authStateChanges();
  Future<AuthUser> signInWithEmail(String email, String password);
  Future<AuthUser> createAccountWithEmail(String email, String password);
  Future<void> sendPasswordReset(String email);
  Future<void> deleteCurrentUser();
  Future<void> signOut();
}

class FirebaseAuthService implements AuthService {
  FirebaseAuthService({FirebaseAuth? auth})
    : _auth = auth ?? FirebaseAuth.instance {
    if (kIsWeb) {
      // Session durable sur le web : elle survit à la fermeture de l'onglet.
      _auth.setPersistence(Persistence.LOCAL);
    }
  }

  final FirebaseAuth _auth;

  static AuthUser? _map(User? user) =>
      user == null ? null : AuthUser(uid: user.uid, email: user.email ?? '');

  Future<T> _guard<T>(Future<T> Function() action) async {
    try {
      return await action();
    } on FirebaseAuthException catch (e) {
      throw fromFirebaseCode(e.code);
    }
  }

  @override
  Stream<AuthUser?> authStateChanges() => _auth.authStateChanges().map(_map);

  @override
  Future<AuthUser> signInWithEmail(String email, String password) =>
      _guard(() async {
        final cred = await _auth.signInWithEmailAndPassword(
          email: email.trim(),
          password: password,
        );
        return _map(cred.user)!;
      });

  @override
  Future<AuthUser> createAccountWithEmail(String email, String password) {
    if (password.length < 8) {
      return Future.error(const AuthFailure(_msgPasswordTooShort));
    }
    return _guard(() async {
      final cred = await _auth.createUserWithEmailAndPassword(
        email: email.trim(),
        password: password,
      );
      return _map(cred.user)!;
    });
  }

  @override
  Future<void> sendPasswordReset(String email) =>
      _guard(() => _auth.sendPasswordResetEmail(email: email.trim()));

  @override
  Future<void> deleteCurrentUser() =>
      _guard(() async => _auth.currentUser?.delete());

  @override
  Future<void> signOut() => _guard(_auth.signOut);
}
