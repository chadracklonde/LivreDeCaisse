import 'package:firebase_auth/firebase_auth.dart';

/// Utilisateur connecté, réduit à ce dont l'application a besoin.
class AuthUser {
  const AuthUser({required this.uid, required this.email});

  final String uid;
  final String email;
}

/// Échec de connexion, avec un message déjà prêt pour l'écran et, s'il est
/// connu, le code d'origine.
class AuthFailure implements Exception {
  const AuthFailure(this.messageFr, {this.code});

  final String messageFr;
  final String? code;

  /// Un compte existe déjà pour cette adresse.
  bool get emailAlreadyInUse => code == 'email-already-in-use';

  bool get noNetwork => code == 'network-request-failed';

  bool get wrongCredentials => const {
    'invalid-credential',
    'wrong-password',
    'user-not-found',
  }.contains(code);

  /// La session de la personne attendue est finie sur cet appareil.
  bool get sessionLost => code == _sessionLost;

  @override
  String toString() => messageFr;
}

const _sessionLost = 'no-current-user';

const _msgPasswordTooShort =
    'Le mot de passe doit contenir au moins 8 caractères.';

/// Traduit un code d'erreur du service d'authentification en message français.
AuthFailure fromFirebaseCode(String code) {
  switch (code) {
    case 'invalid-credential':
    case 'wrong-password':
    case 'user-not-found':
      return AuthFailure('E-mail ou mot de passe incorrect.', code: code);
    case 'network-request-failed':
      return AuthFailure(
        'Pas de connexion : la première connexion sur un appareil demande le réseau.',
        code: code,
      );
    case 'email-already-in-use':
      return AuthFailure('Cette adresse e-mail est déjà utilisée.', code: code);
    case 'invalid-email':
      return AuthFailure('Adresse e-mail invalide.', code: code);
    case 'too-many-requests':
      return AuthFailure(
        'Trop de tentatives. Réessayez dans quelques minutes.',
        code: code,
      );
    case 'user-disabled':
      return AuthFailure('Ce compte est désactivé.', code: code);
    case _sessionLost:
      return AuthFailure(
        "Vous n'êtes plus connecté avec ce compte : reconnectez-vous, puis "
        'recommencez.',
        code: code,
      );
    case 'weak-password':
      return AuthFailure(
        'Mot de passe trop faible : au moins 8 caractères, mêlant lettres et chiffres.',
        code: code,
      );
    default:
      return AuthFailure('Une erreur est survenue. Réessayez.', code: code);
  }
}

abstract class AuthService {
  Stream<AuthUser?> authStateChanges();
  Future<AuthUser> signInWithEmail(String email, String password);
  Future<AuthUser> createAccountWithEmail(String email, String password);
  Future<void> sendPasswordReset(String email);

  /// Vérifie le mot de passe de la personne connectée, auprès du serveur : une
  /// suppression de compte l'exige. Lève [AuthFailure], sans déconnecter.
  Future<void> reauthenticate(String password);

  /// Supprime le compte connecté. Avec [uid], lève [AuthFailure] si ce n'est pas
  /// ou plus le sien : dans un navigateur, un autre onglet a pu changer de
  /// compte.
  Future<void> deleteCurrentUser({String? uid});
  Future<void> signOut();
}

class FirebaseAuthService implements AuthService {
  // La persistance de session sur le web est réglée dans main.dart, avant
  // runApp.
  FirebaseAuthService({FirebaseAuth? auth})
    : _auth = auth ?? FirebaseAuth.instance;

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
  Future<void> reauthenticate(String password) => _guard(() async {
    final user = _auth.currentUser, email = user?.email;
    if (user == null || email == null) {
      throw FirebaseAuthException(code: _sessionLost);
    }
    await user.reauthenticateWithCredential(
      EmailAuthProvider.credential(email: email, password: password),
    );
  });

  @override
  Future<void> deleteCurrentUser({String? uid}) => _guard(() async {
    final user = _auth.currentUser;
    if (uid != null && user?.uid != uid) {
      throw FirebaseAuthException(code: _sessionLost);
    }
    await user?.delete();
  });

  @override
  Future<void> signOut() => _guard(_auth.signOut);
}
